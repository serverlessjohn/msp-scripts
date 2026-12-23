# Get-ServerRoles

Documents a Windows server in Markdown, ready to paste into your documentation. It reports what the server is, which roles and applications are in use, what stops if it goes offline, and what still needs checking by a person. The script only reads information and changes no server settings.

Useful when you walk into an unfamiliar environment (a new client, an inherited server, an undocumented box in a closet) and need to know a server's job before you touch it.

## What it shows

- **Purpose**: a one-line summary of what the server was detected doing
- **Server details, network and disks**
- **Installed roles**: installed does not mean in use
- **Workloads, when present**: domain controllers and FSMO roles, DNS, DHCP, RADIUS clients, shared printers, file shares, Hyper-V virtual machines, IIS websites and SQL Server
- **Installed applications**: non-Microsoft only
- **Agents and other services**: backup, security and management agents, plus any other running application services with their publisher and signature
- **Impact if offline**
- **Risks and recommendations**: low disk space, a single domain controller, nearly full DHCP scopes, support end dates and similar
- **Items to verify**: anything the script could not read or a person needs to confirm

If a check fails, the report says "Could not be read" instead of "None found".

## Usage

Run these from an elevated (Run as Administrator) PowerShell window. The script stops if it is not elevated.

Copy the report to the clipboard:

```powershell
.\Get-ServerRoles.ps1 | Set-Clipboard
```

Also find the newest file in each file share (can be slow on large shares):

```powershell
.\Get-ServerRoles.ps1 -CheckShareActivity | Set-Clipboard
```

Save the report to a file (the folder must already exist):

```powershell
.\Get-ServerRoles.ps1 | Out-File "C:\scripts\$env:COMPUTERNAME.md" -Encoding utf8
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

Shortened, from a made-up server:

```markdown
**PURPOSE**

DC01 is a domain controller (PDC Emulator) in contoso.local. Detected uses: Active Directory authentication and Group Policy; DNS; DHCP; print server.

**DHCP SCOPES**

- **Office LAN** (192.168.1.0, Active): 192.168.1.50 to 192.168.1.200, 134 in use, 17 free (89%), failover: no

**IMPACT IF OFFLINE**

- This is the only domain controller. Domain authentication and Group Policy will be unavailable, and computers may allow cached sign-in only.
- Printing through the shared printers on this server will stop.

**RISKS AND RECOMMENDATIONS**

- **Low disk space:** Drive C: has 12% free.
- **DHCP scope nearly full:** Office LAN.

**ITEMS TO VERIFY (remove once confirmed)**

- **Backups:** confirm the last successful backup and the last tested restore.
```

## Notes

- Requires Windows PowerShell 5.1.
- The report contains internal details such as IP addresses, the serial number and share paths. Store it with the client's documentation, not anywhere public.
- To recognize more agents, add them to `$agentTypes` in the script.
- Support end dates come from tables in the script. Versions not in the tables are listed under Items to Verify.
