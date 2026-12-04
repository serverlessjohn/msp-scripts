#Requires -Version 5.1
<#
.SYNOPSIS
    Shows what a Windows server is and what it does, in plain English.

.DESCRIPTION
    Prints a quick summary of the machine (name, OS, domain, domain role,
    hardware, last boot), then lists every installed server role, role
    service and feature. On a domain controller it also shows which FSMO
    roles it holds. Finally, it checks for common application services
    (SQL Server, Exchange, Veeam, IIS, DHCP, DNS, AD DS, RDS, Print, WSUS,
    File Sharing) and shows their status and startup type.

    Useful when you walk into an unfamiliar environment and need to know
    what a server is doing before you touch it.

.EXAMPLE
    .\Get-ServerRoles.ps1

    Run locally on the server.

.EXAMPLE
    .\Get-ServerRoles.ps1 | Out-File "$env:USERPROFILE\Desktop\$env:COMPUTERNAME-roles.txt"

    Save the report to a text file on the desktop.

.EXAMPLE
    Invoke-Command -ComputerName SERVER01 -FilePath .\Get-ServerRoles.ps1

    Run against a remote server over PowerShell remoting.

.NOTES
    Read-only: the script changes nothing on the server.
    Run from an elevated PowerShell window for the most complete results.
#>

$cs = Get-CimInstance Win32_ComputerSystem
$os = Get-CimInstance Win32_OperatingSystem

$domainRole = switch ([int]$cs.DomainRole) {
    0 { 'Standalone workstation' }
    1 { 'Member workstation' }
    2 { 'Standalone server (workgroup)' }
    3 { 'Member server' }
    4 { 'Domain controller' }
    5 { 'Domain controller (PDC Emulator)' }
}

"=== SERVER SUMMARY ==="
"Name         : $($cs.Name)"
"OS           : $($os.Caption) (Build $($os.BuildNumber))"
"Domain/WG    : $($cs.Domain)"
"Domain role  : $domainRole"
"Manufacturer : $($cs.Manufacturer) $($cs.Model)"
"Last boot    : $($os.LastBootUpTime)"

if ($os.ProductType -eq 1) {
    "`nThis is not a Windows Server OS, so it has no server roles."
}
else {
    Import-Module ServerManager -ErrorAction SilentlyContinue
    $installed = Get-WindowsFeature | Where-Object Installed

    "`n=== INSTALLED ROLES & ROLE SERVICES ==="
    $installed | Where-Object FeatureType -ne 'Feature' | ForEach-Object {
        ('    ' * ($_.Depth - 1)) + "$($_.DisplayName)  [$($_.Name)]"
    }

    "`n=== INSTALLED FEATURES ==="
    $installed | Where-Object FeatureType -eq 'Feature' | ForEach-Object {
        ('    ' * ($_.Depth - 1)) + "$($_.DisplayName)  [$($_.Name)]"
    }

    if ($cs.DomainRole -ge 4) {
        "`n=== FSMO ROLES ==="
        netdom query fsmo
    }
}

"`n=== KEY APPLICATION SERVICES DETECTED ==="
$appServices = Get-Service -Name 'MSSQL*','SQLAgent*','MSExchange*','Veeam*','W3SVC','DHCPServer','DNS','NTDS','TermService','TermServLicensing','Spooler','WSUSService','LanmanServer' -ErrorAction SilentlyContinue
$appServices | Sort-Object DisplayName | ForEach-Object {
    "{0,-45} {1,-10} {2}" -f $_.DisplayName, $_.Status, $_.StartType
}
