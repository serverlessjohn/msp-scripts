#Requires -Version 5.1
<#
.SYNOPSIS
    Documents a Windows server in Markdown, ready to paste into your documentation.
.DESCRIPTION
    Reports what the server is, which roles and applications are in use, what
    stops if it goes offline, and what still needs checking by a person.
.PARAMETER CheckShareActivity
    Also finds the newest file in each file share. Can be slow on large shares.
.EXAMPLE
    .\Get-ServerRoles.ps1 | Set-Clipboard
.EXAMPLE
    .\Get-ServerRoles.ps1 -CheckShareActivity | Set-Clipboard
.EXAMPLE
    .\Get-ServerRoles.ps1 | Out-File "C:\scripts\$env:COMPUTERNAME.md" -Encoding utf8
.EXAMPLE
    Invoke-Command -ComputerName SERVER01 -FilePath .\Get-ServerRoles.ps1
.NOTES
    Version: 2.1
    Read-only: changes no server settings. Must be run as administrator.
#>
param([switch]$CheckShareActivity)

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Not elevated: results would be incomplete. Right-click PowerShell, select Run as administrator, and run this again.' -ForegroundColor Red
    return
}

$doc     = New-Object 'System.Collections.Generic.List[string]'
$failed  = New-Object 'System.Collections.Generic.List[string]'
$verify  = New-Object 'System.Collections.Generic.List[string]'
$purpose = New-Object 'System.Collections.Generic.List[string]'
$impact  = New-Object 'System.Collections.Generic.List[string]'
$risks   = New-Object 'System.Collections.Generic.List[string]'

# Runs a check and records a failure, so "could not read" never looks like "none"
function Get-Check {
    param([string]$Name, [scriptblock]$Script)
    try { & $Script }
    catch {
        $failed.Add($Name)
        $verify.Add("**${Name}:** could not be read. $($_.Exception.Message)")
    }
}

function Add-Section {
    param([string]$Title, [string[]]$Items, [string]$Check, [string]$Empty = 'None found.')
    $doc.Add('')
    $doc.Add("**$Title**")
    $doc.Add('')
    if ($Check -and $failed.Contains($Check)) { $doc.Add('- Could not be read. See Items to Verify.') }
    elseif (-not $Items) { $doc.Add("- $Empty") }
    else { foreach ($i in $Items) { $doc.Add("- $i") } }
}

function Format-Code { param($Text) '`' + $Text + '`' }

# Extracts the executable from a service path, with or without quotes
function Get-ExePath {
    param([string]$PathName)
    if ($PathName -match '^"([^"]+)"') { $Matches[1] }
    elseif ($PathName -match '^(.+?\.exe)') { $Matches[1] }
}

# ---------- Basic details ----------
$cs   = Get-CimInstance Win32_ComputerSystem
$os   = Get-CimInstance Win32_OperatingSystem
$bios = Get-CimInstance Win32_BIOS
$nics = @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=TRUE')
$services = @(Get-CimInstance Win32_Service)
$svcNames = @($services.Name)
$running  = @($services | Where-Object State -eq 'Running')
$runNames = @($running.Name)
$isDC = $cs.DomainRole -ge 4
$fqdn = if ($cs.PartOfDomain) { "$($cs.Name).$($cs.Domain)" } else { $cs.Name }

$domainRole = switch ([int]$cs.DomainRole) {
    0 { 'Standalone workstation' }
    1 { 'Member workstation' }
    2 { 'Standalone server (workgroup)' }
    3 { 'Member server' }
    4 { 'Domain controller' }
    5 { 'Domain controller (PDC Emulator)' }
}

$details = @(
    "**Name:** $($cs.Name)"
    "**FQDN:** $fqdn"
    "**Domain/Workgroup:** $($cs.Domain)"
    "**Domain role:** $domainRole"
    "**OS:** $($os.Caption) (Build $($os.BuildNumber))"
    "**Platform:** $($cs.Manufacturer) $($cs.Model)"
    "**Serial number:** $($bios.SerialNumber)"
    "**Memory:** $([math]::Round($cs.TotalPhysicalMemory / 1GB)) GB"
    "**Last boot:** $($os.LastBootUpTime.ToString('MM/dd/yyyy HH:mm'))"
    "**Documented:** $((Get-Date).ToString('MM/dd/yyyy HH:mm'))"
)

$network = foreach ($n in $nics) {
    $ips = @($n.IPAddress | Where-Object { $_ -notmatch ':' }) -join ', '
    $mode = if ($n.DHCPEnabled) { 'DHCP' } else { 'static' }
    "**$($n.Description):** $ips ($mode), DNS servers: $($n.DNSServerSearchOrder -join ', ')"
}

# Every DNS server used by a domain computer should resolve the internal domain
if ($cs.PartOfDomain) {
    $dnsServers = @($nics | ForEach-Object { $_.DNSServerSearchOrder } | Where-Object { $_ } | Select-Object -Unique)
    foreach ($ip in $dnsServers) {
        try {
            $null = Resolve-DnsName -Name "_ldap._tcp.dc._msdcs.$($cs.Domain)" -Type SRV -Server $ip -DnsOnly -QuickTimeout -ErrorAction Stop
        }
        catch {
            $risks.Add("**DNS server ${ip}:** Did not resolve the internal domain when tested. Confirm what it is and whether this server should use it.")
        }
    }
}

$disks = foreach ($d in Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3') {
    if ($d.Size) {
        $pct = [math]::Round($d.FreeSpace / $d.Size * 100)
        if ($pct -lt 15) { $risks.Add("**Low disk space:** Drive $($d.DeviceID) has $pct% free.") }
        "**$($d.DeviceID)** $([math]::Round($d.FreeSpace / 1GB)) GB free of $([math]::Round($d.Size / 1GB)) GB ($pct% free)"
    }
}

# ---------- Installed roles ----------
$features = @()
if ($os.ProductType -ne 1) {
    $features = @(Get-Check 'Installed roles' { Get-WindowsFeature -ErrorAction Stop | Where-Object Installed })
}
$roleItems = $features | Where-Object FeatureType -ne 'Feature' | ForEach-Object { "$($_.DisplayName) [$($_.Name)]" }

Add-Section 'SERVER DETAILS' $details
Add-Section 'NETWORK' $network
Add-Section 'DISKS' $disks
Add-Section 'INSTALLED ROLES (installed does not mean in use)' $roleItems 'Installed roles'

# ---------- Active Directory ----------
if ($isDC) {
    $dcs = @(Get-Check 'Domain controllers' { Get-ADDomainController -Filter * -Server $fqdn -ErrorAction Stop })
    $dcItems = foreach ($d in $dcs) {
        $fsmo = if ($d.OperationMasterRoles) { $d.OperationMasterRoles -join ', ' } else { 'none' }
        "**$($d.Name)** ($($d.IPv4Address)), site: $($d.Site), FSMO roles: $fsmo"
    }
    Add-Section 'DOMAIN CONTROLLERS IN THIS DOMAIN' $dcItems 'Domain controllers'
    $purpose.Add('Active Directory authentication and Group Policy')
    if ($dcs.Count -eq 1) {
        $impact.Add('This is the only domain controller. Domain authentication and Group Policy will be unavailable, and computers may allow cached sign-in only.')
        $risks.Add('**Single point of failure:** Consider adding a second domain controller.')
    }
    else { $impact.Add('Domain sign-ins will depend on other domain controllers being available.') }
    if ($runNames -contains 'Spooler') {
        $risks.Add('**Print Spooler on a domain controller:** This is a security risk. Move any shared printers first, then disable the spooler.')
    }
}

# ---------- DNS ----------
if ($svcNames -contains 'DNS') {
    $zones = @(Get-Check 'DNS zones' {
        Get-DnsServerZone -ErrorAction Stop | Where-Object { -not $_.IsAutoCreated -and $_.ZoneName -ne 'TrustAnchors' }
    })
    Add-Section 'DNS ZONES' ($zones | ForEach-Object { "**$($_.ZoneName)** ($($_.ZoneType))" }) 'DNS zones'
    $fwd = @(Get-Check 'DNS forwarders' { (Get-DnsServerForwarder -ErrorAction Stop).IPAddress })
    Add-Section 'DNS FORWARDERS' ($fwd | ForEach-Object { "$_" }) 'DNS forwarders'
    if ($zones) {
        $purpose.Add('DNS')
        $impact.Add('Name resolution, including internet access, may fail on devices that use this server for DNS.')
    }
}

# ---------- DHCP ----------
if ($svcNames -contains 'DHCPServer') {
    $scopes   = @(Get-Check 'DHCP scopes' { Get-DhcpServerv4Scope -ErrorAction Stop })
    $stats    = @(Get-Check 'DHCP usage' { Get-DhcpServerv4ScopeStatistics -ErrorAction Stop })
    $failover = @(Get-Check 'DHCP failover' { Get-DhcpServerv4Failover -ErrorAction Stop })
    $foScopes = @($failover | ForEach-Object { $_.ScopeId } | ForEach-Object { "$_" })
    $scopeItems = foreach ($s in $scopes) {
        $st = $stats | Where-Object { "$($_.ScopeId)" -eq "$($s.ScopeId)" }
        $usage = if ($st) { "$($st.InUse) in use, $($st.Free) free ($([math]::Round($st.PercentageInUse))%)" } else { 'usage unknown' }
        $fo = if ($failed.Contains('DHCP failover')) { 'unknown' } elseif ($foScopes -contains "$($s.ScopeId)") { 'yes' } else { 'no' }
        "**$($s.Name)** ($($s.ScopeId), $($s.State)): $($s.StartRange) to $($s.EndRange), $usage, failover: $fo"
        if ($st -and $st.PercentageInUse -ge 85) { $risks.Add("**DHCP scope nearly full:** $($s.Name).") }
    }
    Add-Section 'DHCP SCOPES' $scopeItems 'DHCP scopes' 'Installed, but no scopes are configured.'
    if ($scopes | Where-Object { "$($_.State)" -eq 'Active' }) {
        $purpose.Add('DHCP')
        $impact.Add('Devices on scopes without failover will not receive new IP addresses, and existing leases will eventually expire.')
    }
}

# ---------- NPS / RADIUS ----------
if ($svcNames -contains 'IAS') {
    $radius = @(Get-Check 'RADIUS clients' { Get-NpsRadiusClient -ErrorAction Stop })
    $radiusItems = @($radius | ForEach-Object { "**$($_.Name)** ($($_.Address)), enabled: $($_.Enabled)" })
    if ($radius) {
        $filter = @{ LogName = 'Security'; Id = 6272; StartTime = (Get-Date).AddDays(-30) }
        $last = Get-WinEvent -FilterHashtable $filter -MaxEvents 1 -ErrorAction SilentlyContinue
        if ($last) { $radiusItems += "**Last successful RADIUS sign-in:** $($last.TimeCreated.ToString('MM/dd/yyyy HH:mm'))" }
        else { $radiusItems += '**Last successful RADIUS sign-in:** none found in the last 30 days (auditing may be off or the log may have rolled over)' }
        $purpose.Add('RADIUS authentication (NPS)')
        $impact.Add('Sign-ins that rely on RADIUS, such as VPN or Wi-Fi, will fail unless another RADIUS server is configured.')
        $verify.Add('**RADIUS use:** confirm on each client device what it uses RADIUS for (VPN, Wi-Fi or admin sign-in).')
    }
    Add-Section 'RADIUS CLIENTS' $radiusItems 'RADIUS clients' 'Installed, but no RADIUS clients are configured.'
}

# ---------- Printers and file shares ----------
if ($runNames -contains 'Spooler') {
    $printers = @(Get-Check 'Shared printers' { Get-Printer -ErrorAction Stop | Where-Object Shared })
    Add-Section 'SHARED PRINTERS' ($printers | ForEach-Object { "**$($_.Name)** (port $(Format-Code $_.PortName))" }) 'Shared printers'
    if ($printers) {
        $purpose.Add('print server')
        $impact.Add('Printing through the shared printers on this server will stop.')
    }
}

$shares = @(Get-Check 'File shares' {
    Get-SmbShare -ErrorAction Stop | Where-Object {
        -not $_.Special -and "$($_.ShareType)" -eq 'FileSystemDirectory' -and $_.Name -notin 'NETLOGON', 'SYSVOL', 'print$'
    }
})
$shareItems = foreach ($s in $shares) {
    $line = "**$($s.Name)** $(Format-Code $s.Path)"
    if ($CheckShareActivity) {
        $newest = Get-ChildItem -LiteralPath $s.Path -Recurse -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($newest) {
            $line += ", newest file: $($newest.LastWriteTime.ToString('MM/dd/yyyy'))"
            if ($newest.LastWriteTime -lt (Get-Date).AddYears(-1)) {
                $verify.Add("**Share $($s.Name):** no file changes found in the past year. Confirm whether it is still needed.")
            }
        }
        else { $line += ', no readable files found' }
    }
    $line
}
Add-Section 'FILE SHARES' $shareItems 'File shares' 'Default shares only.'
if ($shares) {
    $purpose.Add('file shares')
    $impact.Add('Users and applications will lose access to the file shares on this server.')
}

# ---------- Hyper-V and IIS ----------
if ($svcNames -contains 'vmms') {
    $vms = @(Get-Check 'Virtual machines' { Hyper-V\Get-VM -ErrorAction Stop })
    Add-Section 'VIRTUAL MACHINES' ($vms | ForEach-Object { "**$($_.Name)** ($($_.State))" }) 'Virtual machines'
    if ($vms) {
        $purpose.Add('Hyper-V host')
        $impact.Add('All virtual machines on this host will go offline unless they are clustered or replicated.')
    }
}

if ($svcNames -contains 'W3SVC') {
    $sites = @(Get-Check 'IIS websites' { Import-Module WebAdministration -ErrorAction Stop; Get-Website -ErrorAction Stop })
    $siteItems = foreach ($s in $sites) {
        $bind = @($s.bindings.Collection | ForEach-Object { "$($_.protocol) $($_.bindingInformation)" }) -join ', '
        "**$($s.Name)** ($($s.State)): $(Format-Code $bind)"
    }
    Add-Section 'IIS WEBSITES' $siteItems 'IIS websites'
    if ($sites | Where-Object { "$($_.State)" -eq 'Started' }) {
        $purpose.Add('IIS web hosting')
        $impact.Add('Websites and web applications hosted here will be unavailable.')
    }
}

# ---------- SQL Server ----------
$sqlInfo = @{
    11 = @{ Name = 'SQL Server 2012'; End = [datetime]'2022-07-12' }
    12 = @{ Name = 'SQL Server 2014'; End = [datetime]'2024-07-09' }
    13 = @{ Name = 'SQL Server 2016'; End = [datetime]'2026-07-14' }
    14 = @{ Name = 'SQL Server 2017'; End = [datetime]'2027-10-12' }
    15 = @{ Name = 'SQL Server 2019'; End = [datetime]'2030-01-08' }
    16 = @{ Name = 'SQL Server 2022'; End = [datetime]'2033-01-11' }
}
$localIPs = @($nics | ForEach-Object { $_.IPAddress }) + '127.0.0.1', '::1'

# Windows Internal Database (##WID) is a Windows component, not a SQL Server install
$sql = @($services | Where-Object { $_.Name -match '^MSSQL(SERVER$|\$)' -and $_.Name -notmatch '##' })
$sqlItems = @(foreach ($q in $sql) {
    $instance = $q.Name -replace '^MSSQL\$', ''
    $exe = Get-ExePath $q.PathName
    $version = if ($exe -and (Test-Path -LiteralPath $exe)) { (Get-Item -LiteralPath $exe).VersionInfo.ProductVersion }
    $info = if ($version) { $sqlInfo[[int]($version -split '\.')[0]] }
    $label = if ($info) { $info.Name } else { 'SQL Server (release not in script table)' }

    $regRoot = 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server'
    $id = (Get-ItemProperty "$regRoot\Instance Names\SQL" -ErrorAction SilentlyContinue).$instance
    $edition = if ($id) { (Get-ItemProperty "$regRoot\$id\Setup" -ErrorAction SilentlyContinue).Edition }
    if (-not $edition) { $edition = 'edition unknown' }

    "**${instance}:** $label, $edition, build $version ($($q.State))"

    if ($q.State -eq 'Running') {
        $clients = @(Get-NetTCPConnection -OwningProcess $q.ProcessId -State Established -ErrorAction SilentlyContinue |
            Where-Object { $_.RemoteAddress -notin $localIPs } | Select-Object -ExpandProperty RemoteAddress -Unique)
        $clientText = if ($clients) { $clients -join ', ' } else { 'none at time of scan' }
        "**$instance remote connections:** $clientText"
    }
    if ($info) {
        $verb = if ($info.End -lt (Get-Date)) { 'ended' } else { 'ends' }
        $risks.Add("**$label (${instance}):** Extended support $verb $($info.End.ToString('MM/dd/yyyy')). Confirm application compatibility before planning an upgrade.")
    }
    else { $verify.Add("**SQL Server ${instance}:** confirm the version and its support end date.") }
})
$ssrs = @($services | Where-Object { $_.Name -match '^(ReportServer|SQLServerReportingServices)' })
$sqlItems += @($ssrs | ForEach-Object { "**Reporting Services:** $($_.DisplayName) ($($_.State))" })
if ($sqlItems) { Add-Section 'SQL SERVER' $sqlItems }
if ($sql | Where-Object State -eq 'Running') {
    $purpose.Add('SQL Server databases')
    $impact.Add('Applications that use the SQL Server instances on this server will stop working.')
    $verify.Add('**SQL Server:** confirm which applications use each instance and how the databases are backed up. Check connections during business hours.')
}

# ---------- Other known workloads ----------
$known = [ordered]@{
    MSExchangeIS   = 'Exchange Server'
    VeeamBackupSvc = 'Veeam Backup & Replication'
    WsusService    = 'WSUS'
    ADSync         = 'Microsoft Entra Connect sync'
    CertSvc        = 'Certificate authority (AD CS)'
}
foreach ($k in $known.Keys) {
    if ($runNames -contains $k) {
        $purpose.Add($known[$k])
        $impact.Add("$($known[$k]) will be unavailable.")
    }
}

# TermService runs on most servers, so only installed RDS roles count
$rds = @($features | Where-Object Name -in 'RDS-RD-Server', 'RDS-Licensing', 'RDS-Gateway', 'RDS-Web-Access', 'RDS-Connection-Broker')
if ($rds) {
    $purpose.Add("Remote Desktop Services ($($rds.DisplayName -join ', '))")
    $impact.Add('Users who rely on these Remote Desktop Services roles may be unable to connect.')
}

# ---------- Installed applications ----------
$uninstall = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
             'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
$apps = Get-ItemProperty $uninstall -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -and $_.SystemComponent -ne 1 -and $_.Publisher -notmatch '^Microsoft' } |
    ForEach-Object { "**$($_.DisplayName)** $($_.DisplayVersion) ($($_.Publisher))" } | Sort-Object -Unique
Add-Section 'INSTALLED APPLICATIONS (non-Microsoft)' $apps

# ---------- Agents and other services ----------
# Common products only. Add your own here. Patterns match the service name, display name or path.
$agentTypes = [ordered]@{
    'Security'          = 'Bitdefender|Carbon Black|Cisco Umbrella|CrowdStrike|Cylance|DNSFilter|\bESET\b|Huntress|Malwarebytes|SentinelOne|Sophos|Symantec|Trend Micro|Webroot'
    'Remote management' = 'AnyDesk|\bAtera|CentraStage|ConnectWise|Kaseya|LogMeIn|N-able|ncstreamer|Ninja|Pulseway|ScreenConnect|Splashtop|TeamViewer'
    'Backup'            = 'Acronis|Arcserve|Axcient|Backup Exec|Commvault|Datto|MSP360|NAKIVO|Rubrik|StorageCraft|Veeam|Veritas'
}
$agentItems = New-Object 'System.Collections.Generic.List[string]'
$otherItems = New-Object 'System.Collections.Generic.List[string]'
$appServices = $running | Where-Object {
    $_.PathName -and $_.PathName -notmatch '\\Windows\\|\\Windows Defender' -and
    $_.Name -notmatch '^(MSSQL|SQL|ReportServer)'
} | Sort-Object DisplayName

foreach ($s in $appServices) {
    $text = "$($s.Name) $($s.DisplayName) $($s.PathName)"
    $type = $agentTypes.Keys | Where-Object { $text -match $agentTypes[$_] } | Select-Object -First 1
    if ($type) {
        $agentItems.Add("**${type}:** $($s.DisplayName) [$(Format-Code $s.Name)]")
        continue
    }
    $publisher = 'publisher unknown'
    $signature = 'not checked'
    $exe = Get-ExePath $s.PathName
    if ($exe -and (Test-Path -LiteralPath $exe)) {
        $company = (Get-Item -LiteralPath $exe).VersionInfo.CompanyName
        if ($company) { $publisher = $company.Trim() }
        $signature = "$((Get-AuthenticodeSignature -LiteralPath $exe).Status)"
    }
    $otherItems.Add("$($s.DisplayName) [$(Format-Code $s.Name)], $publisher, signature: $signature, runs as $($s.StartName)")
    if ($signature -ne 'Valid') {
        $verify.Add("**Service $($s.DisplayName):** signature result is '$signature'. Confirm what it is and who installed it.")
    }
}
Add-Section 'BACKUP, SECURITY AND MANAGEMENT AGENTS' ($agentItems | Sort-Object)
Add-Section 'OTHER RUNNING APPLICATION SERVICES' $otherItems

# ---------- OS support dates ----------
$eol = @{
    '9200'  = [datetime]'2023-10-10'   # 2012
    '9600'  = [datetime]'2023-10-10'   # 2012 R2
    '14393' = [datetime]'2027-01-12'   # 2016
    '17763' = [datetime]'2029-01-09'   # 2019
    '20348' = [datetime]'2031-10-14'   # 2022
}
if ($os.ProductType -ne 1) {
    $end = $eol["$($os.BuildNumber)"]
    if ($end) {
        $verb = if ($end -lt (Get-Date)) { 'ended' } else { 'ends' }
        $risks.Add("**Windows Server support:** Extended support $verb $($end.ToString('MM/dd/yyyy')). Plan the replacement accordingly.")
    }
    else { $verify.Add("**Windows Server support:** build $($os.BuildNumber) is not in the script table. Look up its end date.") }
}

$verify.Add('**Backups:** confirm the last successful backup and the last tested restore.')
$verify.Add('**Applications:** confirm that key applications are still in use and supported by their vendors.')
$impact.Add('Schedule reboots and maintenance outside business hours.')

Add-Section 'IMPACT IF OFFLINE' $impact
Add-Section 'RISKS AND RECOMMENDATIONS' $risks
Add-Section 'ITEMS TO VERIFY (remove once confirmed)' $verify

# ---------- Output ----------
$summary = if ($purpose.Count) { "Detected uses: $($purpose -join '; ')." }
           else { 'No common server workload was detected. Review the installed applications and other running services below.' }
$top = @('**PURPOSE**', '', "$($cs.Name) is a $($domainRole.Substring(0,1).ToLower() + $domainRole.Substring(1)) in $($cs.Domain). $summary")
($top + $doc.ToArray()) -join "`r`n"