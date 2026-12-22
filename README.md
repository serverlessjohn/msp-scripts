# msp-scripts

PowerShell scripts for day-to-day MSP work on client machines. Each script lives in its own folder with a README.

| Script | What it does |
|--------|--------------|
| [laps-entra](laps-entra/) | Finds out why a device isn't backing up its Windows LAPS password to Microsoft Entra ID, and can fix the common causes with `-Fix` |
| [mfa-report](mfa-report/) | Lists admins and licensed users in a Microsoft 365 tenant who have no MFA method registered, and exports a CSV |
| [server-roles](server-roles/) | Shows what a Windows server is and does in plain English: summary, roles, features, FSMO roles and key services |
| [speedtest](speedtest/) | Runs an Ookla Speedtest on a Windows machine without installing anything, then cleans up |

## Running a script

Copy the script to the machine and run it from PowerShell. If the execution policy blocks it:

```powershell
powershell -ExecutionPolicy Bypass -File .\Script-Name.ps1
```

Read a script before running it on a client machine.
