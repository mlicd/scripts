# Scripts and Resources
### Contents

* [**ADAccountReport.ps1**](ADAccountReport.ps1) - Traverse your Active Directory domain starting at a search base DN of your choice, and output a CSV file of user account information.
* [**Get-EntraEnterpriseAppInventory.ps1**](Get-EntraEnterpriseAppInventory.ps1) - Export a CSV report of Entra Enterprise Apps (service principals) by where the application object lives,
  and reports app-only permissions, delegated grants, and credential expiry.
* [**Get-OktaGroupReport.ps1**](Get-OktaGroupReport.ps1) - Export CSV of Okta groups, flag groups that might be used as exemption for MFA (using a keyword list).
* [**Invoke-OktaQuery.ps1**](Invoke-OktaQuery.ps1) - Export CSV report of data from Okta, supply parameter corresponding to the type of report you need.

### KQL
* [**KQL Entra-Okta sign-ins for a user**](KQL%20Entra-Okta%20sign-ins%20for%20a%20user.txt) - Query Azure Log Analytics SigninLogs and OktaV2_CL tables for related interactive sign-in activity.

### Resources
* [**Okta-event-types-reference.md**](okta-event-types-reference.md) - A reference for Okta events ingested to SIEM. 
