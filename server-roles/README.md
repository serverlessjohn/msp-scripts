# Get-ServerRoles

Tells you what a Windows server is and what it's doing, in plain English. The script only reads information and changes nothing on the server.

Useful when you walk into an unfamiliar environment (a new client, an inherited server, an undocumented box in a closet) and need to know a server's job before you touch it.

## What it shows

- **Server summary**: name, OS and build, domain or workgroup, domain role, hardware, last boot time
- **Installed roles and role services**: indented so you can see which services belong to which role
- **Installed features**
- **FSMO roles**: only on a domain controller
- **Key application services**: SQL Server, Exchange, Veeam, IIS, DHCP, DNS, AD DS, Remote Desktop, Print Spooler, WSUS and File Sharing, with status and startup type

On Windows 10/11 it shows the summary and services, and says there are no server roles.

## Usage

From a copy of the script:

```powershell
.\Get-ServerRoles.ps1
```

Save the report to a text file (to attach to a ticket or the client's documentation):

```powershell
.\Get-ServerRoles.ps1 | Out-File "$env:USERPROFILE\Desktop\$env:COMPUTERNAME-roles.txt"
```

Run it against a remote server (PowerShell remoting must be enabled):

```powershell
Invoke-Command -ComputerName SERVER01 -FilePath .\Get-ServerRoles.ps1
```

If the execution policy blocks the script:

```powershell
powershell -ExecutionPolicy Bypass -File .\Get-ServerRoles.ps1
```

## Example output

```
=== SERVER SUMMARY ===
Name         : DC01
OS           : Microsoft Windows Server 2019 Standard (Build 17763)
Domain/WG    : contoso.local
Domain role  : Domain controller (PDC Emulator)
Manufacturer : Dell Inc. PowerEdge R740
Last boot    : 11/28/2026 2:14:07 AM

=== INSTALLED ROLES & ROLE SERVICES ===
Active Directory Domain Services  [AD-Domain-Services]
DHCP Server  [DHCP]
DNS Server  [DNS]
File and Storage Services  [FileAndStorage-Services]
    File and iSCSI Services  [File-Services]
        File Server  [FS-FileServer]
    Storage Services  [Storage-Services]

=== INSTALLED FEATURES ===
Group Policy Management  [GPMC]
Remote Server Administration Tools  [RSAT]
    Role Administration Tools  [RSAT-Role-Tools]
...

=== FSMO ROLES ===
Schema master               DC01.contoso.local
Domain naming master        DC01.contoso.local
PDC                         DC01.contoso.local
RID pool manager            DC01.contoso.local
Infrastructure master       DC01.contoso.local
The command completed successfully.

=== KEY APPLICATION SERVICES DETECTED ===
Active Directory Domain Services              Running    Automatic
DHCP Server                                   Running    Automatic
DNS Server                                    Running    Automatic
Print Spooler                                 Running    Automatic
Server                                        Running    Automatic
```

## Notes

- Requires Windows PowerShell 5.1. Works on Windows Server 2012 R2 and later.
- Run from an elevated (Run as Administrator) PowerShell window for the most complete results.
- `netdom` for the FSMO section is present on domain controllers by default.
