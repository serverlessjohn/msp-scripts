# Get-MfaReport

Lists admins and licensed users in a Microsoft 365 tenant who have no MFA method registered, using Microsoft Graph. The script only reads information and changes nothing in the tenant.

## Prerequisites

- The Microsoft Graph PowerShell module: `Install-Module Microsoft.Graph -Scope CurrentUser`
- An account with Global Reader or Global Administrator (or Authentication Administrator plus Directory Readers)
- Admin consent for the Microsoft Graph PowerShell app the first time you run it in a tenant

The script asks for these read-only scopes: `User.Read.All`, `Directory.Read.All`, `RoleManagement.Read.Directory` and `UserAuthenticationMethod.Read.All`.

## Usage

Run it interactively. A sign-in window opens.

```powershell
# Full report, CSV saved to C:\Temp
.\Get-MfaReport.ps1

# Skip disabled accounts and save the CSV somewhere else
.\Get-MfaReport.ps1 -ExcludeDisabled -ExportPath "D:\Reports"
```

## Parameters

| Parameter | Default | Description |
|---|---|---|
| `-ExportPath` | `C:\Temp` | Folder for the CSV. Created if it doesn't exist |
| `-ExcludeDisabled` | off | Leaves disabled accounts out of the report |

## What it shows

- **Admins without MFA**, with their roles, including roles held through a group
- **Licensed users without MFA** (non-admins)
- **Could not check**: accounts whose methods couldn't be read, with the error
- **Summary** counts

Every checked account goes into `MFA_Report_<tenant>_<date>.csv`, with its registered methods.

## What counts as MFA

Microsoft Authenticator, phone, FIDO2, Windows Hello for Business, software OTP, hardware OTP, platform credential and certificate. Password, email and Temporary Access Pass don't count.

## Notes

- It reports whether a method is **registered**, not whether MFA is **enforced**. Check Conditional Access or security defaults for that.
- Only active role assignments are checked. Someone who is only *eligible* for a role through PIM isn't flagged as an admin, and is left out entirely if they are also unlicensed.
- The script contains no tenant-specific data. Do not commit the CSV. It contains user names and MFA status.
