<#
.SYNOPSIS
  Reports admins and licensed users with no MFA method registered (Microsoft Graph).
.NOTES
  Run interactively. Sign in as Global Reader / Global Admin (or Authentication Admin + Directory Reader).
  First run in a tenant requires admin consent for the Microsoft Graph PowerShell app.
  Install module if needed:  Install-Module Microsoft.Graph -Scope CurrentUser
#>

param(
    [string]$ExportPath = "C:\Temp",
    [switch]$ExcludeDisabled
)

$scopes = @(
    "User.Read.All",
    "Directory.Read.All",
    "RoleManagement.Read.Directory",
    "UserAuthenticationMethod.Read.All"
)

Connect-MgGraph -Scopes $scopes -NoWelcome
$ctx = Get-MgContext
$org = Get-MgOrganization
Write-Host "Connected to: $($org.DisplayName) ($($ctx.TenantId)) as $($ctx.Account)" -ForegroundColor Cyan

# Methods that count as MFA-capable (password, email and TAP are excluded on purpose)
$mfaTypes = @{
    '#microsoft.graph.microsoftAuthenticatorAuthenticationMethod'  = 'Authenticator'
    '#microsoft.graph.phoneAuthenticationMethod'                   = 'Phone'
    '#microsoft.graph.fido2AuthenticationMethod'                   = 'FIDO2'
    '#microsoft.graph.windowsHelloForBusinessAuthenticationMethod' = 'WHfB'
    '#microsoft.graph.softwareOathAuthenticationMethod'            = 'SoftwareOTP'
    '#microsoft.graph.hardwareOathAuthenticationMethod'            = 'HardwareOTP'
    '#microsoft.graph.platformCredentialAuthenticationMethod'      = 'PlatformCredential'
    '#microsoft.graph.x509CertificateAuthenticationMethod'         = 'Certificate'
}

# ---- Build admin map (active directory roles, including role-assignable groups) ----
Write-Host "Collecting directory role members..." -ForegroundColor Cyan
$adminMap = @{}
function Add-AdminRole($userId, $roleName) {
    if (-not $adminMap.ContainsKey($userId)) { $adminMap[$userId] = [System.Collections.Generic.List[string]]::new() }
    if (-not $adminMap[$userId].Contains($roleName)) { $adminMap[$userId].Add($roleName) }
}

foreach ($role in Get-MgDirectoryRole -All) {
    foreach ($m in Get-MgDirectoryRoleMember -DirectoryRoleId $role.Id -All) {
        switch ($m.AdditionalProperties['@odata.type']) {
            '#microsoft.graph.user'  { Add-AdminRole $m.Id $role.DisplayName }
            '#microsoft.graph.group' {
                foreach ($gm in Get-MgGroupTransitiveMember -GroupId $m.Id -All) {
                    if ($gm.AdditionalProperties['@odata.type'] -eq '#microsoft.graph.user') {
                        Add-AdminRole $gm.Id "$($role.DisplayName) (via group)"
                    }
                }
            }
        }
    }
}

# ---- Get users ----
Write-Host "Collecting users..." -ForegroundColor Cyan
$users = Get-MgUser -All -Property Id,DisplayName,UserPrincipalName,AccountEnabled,AssignedLicenses,UserType

$targets = $users | Where-Object {
    ($adminMap.ContainsKey($_.Id) -or $_.AssignedLicenses.Count -gt 0) -and
    (-not $ExcludeDisabled -or $_.AccountEnabled)
}

Write-Host "Checking authentication methods for $($targets.Count) users..." -ForegroundColor Cyan
$results = foreach ($u in $targets) {
    try {
        $methods = Get-MgUserAuthenticationMethod -UserId $u.Id -ErrorAction Stop
        $types   = $methods | ForEach-Object { $_.AdditionalProperties['@odata.type'] }
        $mfa     = @($types | Where-Object { $mfaTypes.ContainsKey($_) } | ForEach-Object { $mfaTypes[$_] } | Sort-Object -Unique)
        $err     = $null
    } catch {
        $mfa = @(); $err = $_.Exception.Message
    }

    [pscustomobject]@{
        DisplayName   = $u.DisplayName
        UPN           = $u.UserPrincipalName
        Enabled       = $u.AccountEnabled
        UserType      = $u.UserType
        IsAdmin       = $adminMap.ContainsKey($u.Id)
        AdminRoles    = if ($adminMap.ContainsKey($u.Id)) { $adminMap[$u.Id] -join '; ' } else { '' }
        Licensed      = $u.AssignedLicenses.Count -gt 0
        MfaRegistered = $mfa.Count -gt 0
        MfaMethods    = $mfa -join ', '
        Error         = $err
    }
}

$adminsNoMfa   = $results | Where-Object { $_.IsAdmin -and -not $_.MfaRegistered -and -not $_.Error }
$licensedNoMfa = $results | Where-Object { -not $_.IsAdmin -and $_.Licensed -and -not $_.MfaRegistered -and -not $_.Error }
$errors        = $results | Where-Object { $_.Error }

# ---- Output ----
Write-Host "`n===== ADMINS WITHOUT MFA ($(@($adminsNoMfa).Count)) =====" -ForegroundColor Red
foreach ($r in $adminsNoMfa) {
    Write-Host ("{0,-30} {1,-45} Enabled:{2,-6} Roles: {3}" -f $r.DisplayName, $r.UPN, $r.Enabled, $r.AdminRoles) -ForegroundColor Red
}

Write-Host "`n===== LICENSED USERS WITHOUT MFA ($(@($licensedNoMfa).Count)) =====" -ForegroundColor Yellow
foreach ($r in $licensedNoMfa) {
    Write-Host ("{0,-30} {1,-45} Enabled:{2}" -f $r.DisplayName, $r.UPN, $r.Enabled) -ForegroundColor Yellow
}

if ($errors) {
    Write-Host "`n===== COULD NOT CHECK ($(@($errors).Count)) =====" -ForegroundColor Magenta
    foreach ($r in $errors) { Write-Host "$($r.UPN): $($r.Error)" -ForegroundColor Magenta }
}

$adminTotal    = @($results | Where-Object IsAdmin).Count
$licensedTotal = @($results | Where-Object { -not $_.IsAdmin -and $_.Licensed }).Count
Write-Host "`n===== SUMMARY =====" -ForegroundColor Cyan
Write-Host "Admins:          $adminTotal total, $(@($adminsNoMfa).Count) without MFA"
Write-Host "Licensed users:  $licensedTotal total (non-admin), $(@($licensedNoMfa).Count) without MFA"

# ---- Export ----
if (-not (Test-Path $ExportPath)) { New-Item -ItemType Directory -Path $ExportPath | Out-Null }
$safeName = ($org.DisplayName -replace '[^\w\-]', '_')
$file = Join-Path $ExportPath "MFA_Report_${safeName}_$(Get-Date -Format yyyyMMdd_HHmm).csv"
$results | Sort-Object IsAdmin, MfaRegistered -Descending | Export-Csv $file -NoTypeInformation
Write-Host "Full report exported to $file" -ForegroundColor Green

Disconnect-MgGraph | Out-Null