#Requires -Modules Microsoft.Graph.Applications, Microsoft.Graph.Identity.SignIns
<#
.SYNOPSIS
  Classifies Enterprise Apps (service principals) by where the application object lives,
  and reports app-only permissions, delegated grants, and credential expiry. Read-only.

.EXAMPLE
  .\Get-EnterpriseAppInventory.ps1 -NameStartsWith 'Acme'
  .\Get-EnterpriseAppInventory.ps1                       # full tenant, excludes Microsoft first-party
#>
param(
    [string]$NameStartsWith,
    [switch]$IncludeMicrosoft,
    [string]$OutFile = ".\enterprise-apps-$(Get-Date -Format yyyyMMdd).csv"
)

$clock = [Diagnostics.Stopwatch]::StartNew()
function Step([string]$msg) { Write-Host ("[{0:mm\:ss}] {1}" -f $clock.Elapsed, $msg) -ForegroundColor Cyan }

# Reuse the existing session if it already has the needed scopes
$needed = 'Application.Read.All', 'DelegatedPermissionGrant.Read.All'
$ctx = Get-MgContext
if (-not $ctx -or ($needed | Where-Object { $_ -notin $ctx.Scopes })) {
    Step 'Connecting to Microsoft Graph...'
    Connect-MgGraph -Scopes $needed -NoWelcome
}
Step "Connected as $((Get-MgContext).Account)"
$now = (Get-Date).ToUniversalTime()

# Known Microsoft first-party owner tenants (not exhaustive; review any 'Unknown' rows)
$msTenants = @('f8cdef31-a31e-4b4a-93e4-5f571e91255a', '72f988bf-86f1-41af-91ab-2d7cd011db47')

# 1. App registrations in our tenant (credentials for our apps live on the application object)
Step 'Loading app registrations...'
$ourApps = @{}
Get-MgApplication -All -PageSize 999 -Property id, appId, signInAudience, passwordCredentials, keyCredentials |
    ForEach-Object { $ourApps[$_.AppId] = $_ }
Step "  $($ourApps.Count) app registrations"

# 2. Service principals
Step 'Loading service principals...'
$spParams = @{
    All      = $true
    PageSize = 999
    Property = @('id', 'appId', 'displayName', 'appOwnerOrganizationId', 'servicePrincipalType',
                 'appRoleAssignmentRequired', 'passwordCredentials', 'keyCredentials')
}
if ($NameStartsWith) { $spParams.Filter = "startswith(displayName,'$NameStartsWith')" }
$sps = @(Get-MgServicePrincipal @spParams)
Step "  $($sps.Count) service principals"

# 3. Delegated grants: one bulk call instead of one call per service principal
Step 'Loading delegated permission grants (bulk)...'
$grantsByClient = @{}
Get-MgOauth2PermissionGrant -All -PageSize 999 | ForEach-Object {
    if (-not $grantsByClient.ContainsKey($_.ClientId)) { $grantsByClient[$_.ClientId] = [System.Collections.Generic.List[object]]::new() }
    $grantsByClient[$_.ClientId].Add($_)
}
Step "  grants found for $($grantsByClient.Count) clients"

# Cache resource service principals to resolve app role GUIDs and resource names
$resCache = @{}
function Get-Resource([string]$id) {
    if (-not $resCache.ContainsKey($id)) {
        $resCache[$id] = Get-MgServicePrincipal -ServicePrincipalId $id -Property id, displayName, appRoles
    }
    $resCache[$id]
}

# 4. Per-service-principal detail
Step 'Processing service principals (app role assignments, credentials)...'
$total = $sps.Count; $i = 0; $skipped = 0
$loop = [Diagnostics.Stopwatch]::StartNew()

$rows = foreach ($sp in $sps) {
    $i++
    $pct = [int](100 * $i / [Math]::Max($total, 1))
    $eta = if ($i -gt 5) { [TimeSpan]::FromSeconds($loop.Elapsed.TotalSeconds / $i * ($total - $i)).ToString('hh\:mm\:ss') } else { '...' }
    Write-Progress -Activity 'Enterprise app inventory' -Status "$i of $total | ETA $eta | $($sp.DisplayName)" -PercentComplete $pct

    $app = $ourApps[$sp.AppId]
    if ($sp.ServicePrincipalType -eq 'ManagedIdentity')     { $category = 'Managed identity' }
    elseif ($app)                                            { $category = "Ours ($($app.SignInAudience))" }
    elseif ("$($sp.AppOwnerOrganizationId)" -in $msTenants)  { $category = 'Microsoft first-party' }
    elseif ($sp.AppOwnerOrganizationId)                      { $category = 'Third-party (vendor tenant)' }
    else                                                     { $category = 'Unknown/legacy' }

    if ($category -eq 'Microsoft first-party' -and -not $IncludeMicrosoft) { $skipped++; continue }

    # App-only permissions (still one call per SP; no tenant-wide bulk endpoint)
    $appPerms = Get-MgServicePrincipalAppRoleAssignment -ServicePrincipalId $sp.Id -All | ForEach-Object {
        $res  = Get-Resource $_.ResourceId
        $role = ($res.AppRoles | Where-Object Id -eq $_.AppRoleId).Value
        "$($res.DisplayName):$(if ($role) { $role } else { 'default' })"
    }

    # Delegated grants from the bulk map
    $grants = @($grantsByClient[$sp.Id])
    $fmt = { param($g) "$((Get-Resource $g.ResourceId).DisplayName):$($g.Scope.Trim())" }
    $tenantWide    = $grants | Where-Object ConsentType -eq 'AllPrincipals' | ForEach-Object { & $fmt $_ }
    $perUser       = @($grants | Where-Object ConsentType -eq 'Principal')
    $perUserScopes = $perUser | ForEach-Object { & $fmt $_ } | Sort-Object -Unique

    # Credentials: visible only when the app object is in our tenant (or added directly to the SP)
    $credSource = if ($app) { $app } else { $sp }
    $creds = @($credSource.PasswordCredentials) + @($credSource.KeyCredentials) | Where-Object { $_ }
    $fics = if ($app) { @(Get-MgApplicationFederatedIdentityCredential -ApplicationId $app.Id -All).Count } else { $null }

    [pscustomobject]@{
        DisplayName          = $sp.DisplayName
        AppId                = $sp.AppId
        Category             = $category
        OwnerTenant          = $sp.AppOwnerOrganizationId
        AssignmentRequired   = $sp.AppRoleAssignmentRequired
        AppOnlyPermissions   = $appPerms -join '; '
        DelegatedTenantWide  = $tenantWide -join '; '
        DelegatedPerUser     = $perUserScopes -join '; '
        PerUserGrantCount    = $perUser.Count
        Secrets              = @($credSource.PasswordCredentials).Count
        Certificates         = @($credSource.KeyCredentials).Count
        FederatedCredentials = $fics
        ExpiredCredentials   = @($creds | Where-Object { $_.EndDateTime -le $now }).Count
        NextExpiryUtc        = $creds.EndDateTime | Where-Object { $_ -gt $now } | Sort-Object | Select-Object -First 1
    }
}
Write-Progress -Activity 'Enterprise app inventory' -Completed

$rows | Export-Csv -Path $OutFile -NoTypeInformation
$rows | Format-Table DisplayName, Category, AssignmentRequired, Secrets, NextExpiryUtc -AutoSize
Step "Done. $(@($rows).Count) rows written to $OutFile ($skipped Microsoft first-party skipped)"