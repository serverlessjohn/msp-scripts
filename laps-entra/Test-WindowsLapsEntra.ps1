#Requires -Version 5.1
<#
.SYNOPSIS
    Troubleshoots Windows LAPS password backup to Microsoft Entra ID, with optional remediation.

.DESCRIPTION
    Run on an Entra-joined or hybrid-joined Windows device after Microsoft Entra LAPS has been
    enabled in the tenant (Entra admin center > Devices > Device settings >
    "Enable Microsoft Entra Local Administrator Password Solution (LAPS)" = Yes).

    Checks performed:
      - Elevation and 64-bit PowerShell (relaunches in 64-bit when started from a 32-bit host)
      - Windows LAPS support on this OS build
      - Entra join state and device authentication
      - All four Windows LAPS policy roots in precedence order, and which one is in effect
      - A commonly used INCORRECT registry path that Windows LAPS never reads
      - The managed local administrator account
      - A live LAPS processing cycle and the resulting event log entries

    With -Fix, the script writes LAPS policy to the Group Policy root, removes the incorrect
    registry path, and enables the managed account before running the processing cycle.

.PARAMETER Fix
    Applies remediation. Supports -WhatIf.

.PARAMETER RotatePassword
    Forces an immediate password rotation and backup (Reset-LapsPassword) instead of a normal
    processing cycle. Use it to confirm end-to-end backup on a device that is not due for rotation.

.PARAMETER CollectDiagnostics
    Runs Get-LapsDiagnostics and saves the output zip to -DiagnosticsPath.

.EXAMPLE
    .\Test-WindowsLapsEntra.ps1
    Read-only health check.

.EXAMPLE
    .\Test-WindowsLapsEntra.ps1 -Fix -WhatIf
    Shows what remediation would change without changing anything.

.EXAMPLE
    .\Test-WindowsLapsEntra.ps1 -Fix -RotatePassword -Confirm:$false
    Remediates, forces a rotation, and verifies backup. Suitable for RMM deployment.

.NOTES
    Exit codes: 0 = healthy, 1 = problems found, 2 = prerequisites not met.
    Policy roots: https://learn.microsoft.com/windows-server/identity/laps/laps-management-policy-settings
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$Fix,
    [switch]$RotatePassword,

    [ValidateRange(7, 365)]
    [int]$PasswordAgeDays = 30,

    [ValidateRange(8, 64)]
    [int]$PasswordLength = 14,

    # 1=upper, 2=upper+lower, 3=upper+lower+numbers, 4=upper+lower+numbers+specials
    [ValidateRange(1, 8)]
    [int]$PasswordComplexity = 4,

    # 1=reset password, 3=reset+log off, 5=reset+reboot, 11=reset+log off+terminate processes (24H2+)
    [ValidateSet(1, 3, 5, 11)]
    [int]$PostAuthenticationActions = 3,

    [ValidateRange(0, 24)]
    [int]$PostAuthenticationResetDelay = 24,

    [switch]$CollectDiagnostics,
    [string]$DiagnosticsPath = (Join-Path $env:TEMP 'LapsDiagnostics')
)

# ---------- Relaunch in 64-bit PowerShell if started from a 32-bit host (common with RMM agents) ----------
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    $ps64 = Join-Path $env:SystemRoot 'sysnative\WindowsPowerShell\v1.0\powershell.exe'
    if ($PSCommandPath -and (Test-Path $ps64)) {
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
        foreach ($p in $PSBoundParameters.GetEnumerator()) {
            if ($p.Value -is [System.Management.Automation.SwitchParameter]) {
                if ($p.Value.IsPresent) { $argList += "-$($p.Key)" }
            } else {
                $argList += "-$($p.Key)", "$($p.Value)"
            }
        }
        Write-Host 'Relaunching in 64-bit PowerShell...'
        & $ps64 @argList
        exit $LASTEXITCODE
    }
}

# ---------- Constants ----------
$LogName = 'Microsoft-Windows-LAPS/Operational'

# Windows LAPS policy roots, highest precedence first. The first root with at least one value wins.
$Roots = [ordered]@{
    'CSP (Intune/MDM)'    = 'HKLM:\SOFTWARE\Microsoft\Policies\LAPS'
    'Group Policy'        = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\LAPS'
    'Local configuration' = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\LAPS\Config'
    'Legacy LAPS'         = 'HKLM:\SOFTWARE\Policies\Microsoft Services\AdmPwd'
}

# Looks like a policy path but is NOT read by Windows LAPS.
$IncorrectPath = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\LAPS'

# ---------- Helpers ----------
$script:Failures = [System.Collections.Generic.List[string]]::new()
$script:Warnings = [System.Collections.Generic.List[string]]::new()

function Write-Section {
    param([string]$Title)
    Write-Host "`n=== $Title ===" -ForegroundColor White
}

function Write-Check {
    param(
        [ValidateSet('OK', 'INFO', 'WARN', 'FAIL')]
        [string]$Status,
        [string]$Message,
        [string]$Remediation
    )
    $color = @{ OK = 'Green'; INFO = 'Cyan'; WARN = 'Yellow'; FAIL = 'Red' }[$Status]
    Write-Host ('[{0,-4}] {1}' -f $Status, $Message) -ForegroundColor $color
    if ($Remediation) { Write-Host "       -> $Remediation" -ForegroundColor Gray }

    $entry = if ($Remediation) { "$Message -> $Remediation" } else { $Message }
    switch ($Status) {
        'FAIL' { $script:Failures.Add($entry) }
        'WARN' { $script:Warnings.Add($entry) }
    }
}

function Get-RegValues {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $key = Get-Item -LiteralPath $Path
    $values = [ordered]@{}
    foreach ($name in $key.GetValueNames()) {
        if ($name) { $values[$name] = $key.GetValue($name) }
    }
    return , $values
}

function Get-DsregValue {
    param([string[]]$Output, [string]$Name)
    $match = $Output | Select-String -Pattern "^\s*$Name\s*:\s*(.+)$" | Select-Object -First 1
    if ($match) { $match.Matches[0].Groups[1].Value.Trim() } else { $null }
}

# ---------- 1. Prerequisites ----------
Write-Section 'Prerequisites'

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Check OK 'Running elevated'
} else {
    Write-Check FAIL 'Not running elevated' 'Run from an elevated PowerShell prompt or as SYSTEM'
    exit 2
}

if ([Environment]::Is64BitProcess) {
    Write-Check OK '64-bit PowerShell'
} else {
    Write-Check FAIL '32-bit PowerShell; LAPS cmdlets and registry views will be wrong' 'Run with %SystemRoot%\sysnative\WindowsPowerShell\v1.0\powershell.exe'
    exit 2
}

$os = Get-CimInstance Win32_OperatingSystem
$cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
Write-Check INFO ("{0} {1} (build {2}.{3})" -f $os.Caption, $cv.DisplayVersion, $cv.CurrentBuild, $cv.UBR)

$lapsCmd = Get-Command Invoke-LapsPolicyProcessing -ErrorAction SilentlyContinue
$lapsLog = Get-WinEvent -ListLog $LogName -ErrorAction SilentlyContinue
if ($lapsCmd -and $lapsLog) {
    Write-Check OK 'Windows LAPS is present on this build'
} else {
    Write-Check FAIL 'Windows LAPS is not present on this build' 'Install the April 11, 2023 or later cumulative update (Windows 10 22H2 / Windows 11 21H2+) or upgrade the OS'
    exit 2
}

$dsreg        = & "$env:SystemRoot\System32\dsregcmd.exe" /status
$aadJoined    = Get-DsregValue $dsreg 'AzureAdJoined'
$domainJoined = Get-DsregValue $dsreg 'DomainJoined'
$tenantName   = Get-DsregValue $dsreg 'TenantName'
$deviceId     = Get-DsregValue $dsreg 'DeviceId'
$authStatus   = Get-DsregValue $dsreg 'DeviceAuthStatus'

if ($aadJoined -eq 'YES') {
    $joinType = if ($domainJoined -eq 'YES') { 'Hybrid Entra joined' } else { 'Entra joined' }
    Write-Check OK "$joinType | Tenant: $tenantName | DeviceId: $deviceId"
} else {
    Write-Check FAIL 'Device is not Entra joined (AzureAdJoined: NO); Entra backup is not possible' 'Join the device to Entra ID (Settings > Accounts > Access work or school)'
}

if ($authStatus) {
    if ($authStatus -eq 'SUCCESS') {
        Write-Check OK 'Device authentication to Entra: SUCCESS'
    } else {
        Write-Check FAIL "Device authentication to Entra: $authStatus" 'Check the device object in Entra (deleted or disabled); rejoin if required'
    }
}

# ---------- 2. Remediation (optional) ----------
if ($Fix) {
    Write-Section 'Remediation'

    $csp = Get-RegValues $Roots['CSP (Intune/MDM)']
    if ($csp -and $csp.Count -gt 0) {
        Write-Check WARN 'An MDM (CSP) LAPS policy exists and overrides Group Policy; values written here will NOT apply' 'Fix the Intune LAPS policy, or unassign it before removing the CSP key'
    }

    $gpRoot = $Roots['Group Policy']
    if ($PSCmdlet.ShouldProcess($gpRoot, 'Write Windows LAPS policy (backup to Entra ID)')) {
        if (-not (Test-Path $gpRoot)) { New-Item -Path $gpRoot -Force | Out-Null }
        $settings = [ordered]@{
            BackupDirectory              = 1
            PasswordAgeDays              = $PasswordAgeDays
            PasswordComplexity           = $PasswordComplexity
            PasswordLength               = $PasswordLength
            PostAuthenticationActions    = $PostAuthenticationActions
            PostAuthenticationResetDelay = $PostAuthenticationResetDelay
        }
        foreach ($name in $settings.Keys) {
            New-ItemProperty -Path $gpRoot -Name $name -Value $settings[$name] -PropertyType DWord -Force | Out-Null
        }
        Write-Check OK "Wrote LAPS policy to $gpRoot"
    }

    if ((Test-Path $IncorrectPath) -and $PSCmdlet.ShouldProcess($IncorrectPath, 'Remove incorrect LAPS registry key')) {
        Remove-Item -Path $IncorrectPath -Recurse -Force
        Write-Check OK "Removed incorrect key $IncorrectPath"
    }
}

# ---------- 3. Policy roots ----------
Write-Section 'LAPS policy roots (highest precedence first)'

$effective = $null
foreach ($name in $Roots.Keys) {
    $path = $Roots[$name]
    $vals = Get-RegValues $path

    if ($null -eq $vals) {
        Write-Check INFO "$name : not present ($path)"
        continue
    }
    if ($vals.Count -eq 0) {
        Write-Check INFO "$name : key exists with no values, ignored ($path)"
        continue
    }

    if (-not $effective) {
        $effective = @{ Name = $name; Path = $path; Values = $vals }
        Write-Check OK "$name : IN EFFECT ($path)"
    } else {
        Write-Check WARN "$name : configured but overridden by $($effective.Name) ($path)"
    }
    foreach ($v in $vals.GetEnumerator()) {
        Write-Host ('         {0,-32} {1}' -f $v.Key, $v.Value)
    }
}

if (Test-Path $IncorrectPath) {
    Write-Check WARN "$IncorrectPath exists but is NOT read by Windows LAPS" 'Move settings to the Group Policy root (run with -Fix)'
}

if (-not $effective) {
    Write-Check FAIL 'No LAPS policy is configured; LAPS will log 10024 (policy disabled)' 'Assign an Intune LAPS policy or run this script with -Fix'
} elseif ($effective.Name -eq 'Legacy LAPS') {
    Write-Check FAIL 'Only a legacy LAPS (AdmPwd) policy is configured; legacy emulation backs up to AD only' 'Configure a Windows LAPS policy with BackupDirectory = 1 (run with -Fix)'
} else {
    $bd = $effective.Values['BackupDirectory']
    if ($bd -eq 1) {
        Write-Check OK 'BackupDirectory = 1 (Microsoft Entra ID)'
    } elseif ($bd -eq 2) {
        Write-Check FAIL 'BackupDirectory = 2 (Active Directory), not Entra ID' 'Set BackupDirectory to 1 in the effective policy source'
    } else {
        Write-Check FAIL "BackupDirectory = $(if ($null -eq $bd) { 'not set' } else { $bd }) (LAPS disabled)" 'Set BackupDirectory to 1 in the effective policy source'
    }

    $age = $effective.Values['PasswordAgeDays']
    if ($null -ne $age -and $age -lt 7) {
        Write-Check WARN "PasswordAgeDays = $age; Entra ID requires at least 7" 'Set PasswordAgeDays between 7 and 365'
    }
}

# ---------- 4. Managed account ----------
Write-Section 'Managed account'

$policyValues = if ($effective) { $effective.Values } else { @{} }
$autoMgmt     = $policyValues['AutomaticAccountManagementEnabled'] -eq 1
$customName   = $policyValues['AdministratorAccountName']

if ($autoMgmt) {
    Write-Check INFO 'Automatic account management is enabled; LAPS creates and manages the account (Windows 11 24H2+)'
} else {
    if ($customName) {
        $account = Get-LocalUser -Name $customName -ErrorAction SilentlyContinue
        $label   = "custom account '$customName'"
    } else {
        $account = Get-LocalUser | Where-Object { $_.SID.Value -like 'S-1-5-21-*-500' }
        $label   = 'built-in Administrator (RID 500)'
    }

    if (-not $account) {
        Write-Check FAIL "Managed account not found: $label" 'Create the account, or clear AdministratorAccountName to use the built-in Administrator'
    } else {
        Write-Check OK "Managed account: $($account.Name) [$($account.SID)]"

        if ($account.Enabled) {
            Write-Check OK 'Account is enabled'
        } elseif ($Fix -and $PSCmdlet.ShouldProcess($account.Name, 'Enable local account')) {
            Enable-LocalUser -InputObject $account
            Write-Check OK "Enabled account $($account.Name)"
        } else {
            Write-Check WARN 'Account is disabled; LAPS can rotate the password, but it cannot be used to sign in' 'Enable the account (Enable-LocalUser) or run with -Fix'
        }

        if ($customName) {
            try {
                $admins = Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop
                if ($admins.SID.Value -contains $account.SID.Value) {
                    Write-Check OK 'Account is a member of local Administrators'
                } else {
                    Write-Check WARN 'Account is NOT a member of local Administrators' "Add-LocalGroupMember -SID 'S-1-5-32-544' -Member '$customName'"
                }
            } catch {
                Write-Check INFO 'Could not enumerate local Administrators (orphaned SIDs?); check membership manually'
            }
        }
    }
}

# ---------- 5. Processing cycle ----------
Write-Section 'LAPS processing cycle'

$start = (Get-Date).AddSeconds(-2)
try {
    if ($RotatePassword) {
        Reset-LapsPassword -ErrorAction Stop
        Write-Check OK 'Reset-LapsPassword completed (forced rotation)'
    } else {
        Invoke-LapsPolicyProcessing -ErrorAction Stop
        Write-Check OK 'Invoke-LapsPolicyProcessing completed'
    }
} catch {
    Write-Check FAIL "LAPS processing failed: $($_.Exception.Message)"
}
Start-Sleep -Seconds 3

$events = @(Get-WinEvent -FilterHashtable @{ LogName = $LogName; StartTime = $start } -ErrorAction SilentlyContinue |
    Sort-Object TimeCreated)

foreach ($e in $events) {
    $firstLine = ($e.Message -split "`r?`n")[0]
    Write-Host ('         {0:HH:mm:ss}  {1,-6} {2,-12} {3}' -f $e.TimeCreated, $e.Id, $e.LevelDisplayName, $firstLine)
}

$ids    = @($events | ForEach-Object { $_.Id })
$errors = @($events | Where-Object { $_.Level -in 1, 2 })

if ($ids -contains 10029) {
    Write-Check OK 'Password rotated and backed up to Microsoft Entra ID (event 10029)'
} elseif ($ids -contains 10024) {
    Write-Check FAIL 'LAPS reports the policy as disabled (event 10024)' 'See the policy roots section: no effective root has BackupDirectory = 1'
} elseif ($errors.Count -gt 0) {
    foreach ($err in $errors) {
        $firstLine = ($err.Message -split "`r?`n")[0]
        $hint = if ($err.Message -match 'not enabled') {
            'Entra admin center > Devices > Device settings > Enable Microsoft Entra LAPS = Yes, Save, wait a few minutes, re-run'
        } else {
            'Review the full event message; run with -CollectDiagnostics for a full trace'
        }
        Write-Check FAIL "Event $($err.Id): $firstLine" $hint
    }
} elseif ($ids -contains 10004) {
    Write-Check OK 'Processing succeeded; no rotation was due'
} else {
    Write-Check WARN 'No LAPS events were recorded for this cycle' 'Re-run, or check the Microsoft-Windows-LAPS/Operational log manually'
}

$lastBackup = Get-WinEvent -FilterHashtable @{ LogName = $LogName; Id = 10029 } -MaxEvents 1 -ErrorAction SilentlyContinue
if ($lastBackup) {
    Write-Check INFO "Most recent Entra backup in local log: $($lastBackup.TimeCreated)"
} elseif ($ids -notcontains 10029) {
    Write-Check WARN 'No successful Entra backup (event 10029) found in the local log' 'Run with -RotatePassword to force a rotation and backup'
}

# ---------- 6. Diagnostics (optional) ----------
if ($CollectDiagnostics) {
    Write-Section 'Diagnostics'
    try {
        if (-not (Test-Path $DiagnosticsPath)) { New-Item -Path $DiagnosticsPath -ItemType Directory -Force | Out-Null }
        Get-LapsDiagnostics -OutputFolder $DiagnosticsPath -ErrorAction Stop | Out-Null
        Write-Check OK "Diagnostics saved to $DiagnosticsPath"
    } catch {
        Write-Check WARN "Get-LapsDiagnostics failed: $($_.Exception.Message)"
    }
}

# ---------- Summary ----------
Write-Section 'Summary'
Write-Host "Device: $env:COMPUTERNAME | DeviceId: $deviceId"
Write-Host 'Verify in portal: Entra admin center > Devices > All devices > [device] > Local administrator password recovery'

if ($script:Failures.Count -eq 0 -and $script:Warnings.Count -eq 0) {
    Write-Check OK 'Windows LAPS is healthy'
    exit 0
}

foreach ($f in $script:Failures) { Write-Host "  FAIL: $f" -ForegroundColor Red }
foreach ($w in $script:Warnings) { Write-Host "  WARN: $w" -ForegroundColor Yellow }

if ($script:Failures.Count -gt 0) { exit 1 } else { exit 0 }
