# Windows LAPS + Microsoft Entra ID Troubleshooter

`Test-WindowsLapsEntra.ps1` diagnoses why a Windows device is not backing up its local administrator password to Microsoft Entra ID, and can optionally fix the most common causes.

## Prerequisites (tenant side)

1. **Entra admin center → Devices → Device settings → Enable Microsoft Entra Local Administrator Password Solution (LAPS) = Yes**, then **Save**.
2. The device is **Entra joined** or **hybrid Entra joined**. Registered (workplace-joined) devices cannot back up to Entra.
3. The OS is Windows 10 22H2 or Windows 11 21H2+ with the April 11, 2023 cumulative update or later.

Intune is **not** required. When there is no MDM, use `-Fix` to configure LAPS through the Group Policy registry root (for example from an RMM).

## Usage

Run from an elevated PowerShell prompt or as SYSTEM:

```powershell
# Read-only health check
.\Test-WindowsLapsEntra.ps1

# Preview remediation
.\Test-WindowsLapsEntra.ps1 -Fix -WhatIf

# Remediate, force a rotation, and verify (RMM-friendly)
.\Test-WindowsLapsEntra.ps1 -Fix -RotatePassword -Confirm:$false

# Collect a full LAPS diagnostics zip
.\Test-WindowsLapsEntra.ps1 -CollectDiagnostics
```

If launched from a 32-bit host (common with RMM agents), the script relaunches itself in 64-bit PowerShell.

## Parameters

| Parameter | Default | Description |
|---|---|---|
| `-Fix` | off | Writes LAPS policy to the Group Policy root, removes the incorrect key, enables the managed account |
| `-RotatePassword` | off | Uses `Reset-LapsPassword` to force an immediate rotation and backup |
| `-PasswordAgeDays` | 30 | 7–365 (Entra minimum is 7) |
| `-PasswordLength` | 14 | 8–64 |
| `-PasswordComplexity` | 4 | 4 = upper + lower + numbers + specials |
| `-PostAuthenticationActions` | 3 | 1 = reset, 3 = reset + log off, 5 = reset + reboot, 11 = reset + log off + terminate processes (24H2+) |
| `-PostAuthenticationResetDelay` | 24 | Hours (0–24) |
| `-CollectDiagnostics` | off | Runs `Get-LapsDiagnostics` |
| `-DiagnosticsPath` | `%TEMP%\LapsDiagnostics` | Output folder for diagnostics |

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Healthy (warnings may be listed) |
| 1 | One or more failures found |
| 2 | Prerequisites not met (not elevated, 32-bit, or Windows LAPS not present) |

## Policy roots (precedence order)

Windows LAPS uses the **first** root that contains at least one value and ignores the others.

| Priority | Source | Registry path |
|---|---|---|
| 1 | CSP (Intune/MDM) | `HKLM\SOFTWARE\Microsoft\Policies\LAPS` |
| 2 | Group Policy | `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\LAPS` |
| 3 | Local configuration | `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\LAPS\Config` |
| 4 | Legacy LAPS | `HKLM\SOFTWARE\Policies\Microsoft Services\AdmPwd` |

> **Common mistake:** `HKLM\SOFTWARE\Policies\Microsoft\Windows\LAPS` looks like a policy path but is **not** read by Windows LAPS. Settings written there produce event 10024 every hour. The script detects this key and removes it with `-Fix`.

Reference: [Windows LAPS policy settings](https://learn.microsoft.com/windows-server/identity/laps/laps-management-policy-settings)

## Key events (Microsoft-Windows-LAPS/Operational)

| Event | Meaning |
|---|---|
| 10003 | Policy processing started |
| 10004 | Policy processing succeeded |
| 10005 | Policy processing failed |
| 10024 | Policy is configured as disabled (no effective root with a backup directory) |
| 10029 | Password successfully backed up to Microsoft Entra ID |

If an error message contains "not enabled", the Entra LAPS toggle in Device settings is off or not yet saved.

## Notes

- The script contains no tenant-specific data. Do not commit diagnostics output. It contains device and tenant identifiers.
- An Intune (CSP) LAPS policy always overrides `-Fix`. Correct or unassign the Intune policy instead.
- Viewing the password requires Global Administrator, Cloud Device Administrator, Intune Administrator, or a custom role with `microsoft.directory/deviceLocalCredentials/password/read`.
