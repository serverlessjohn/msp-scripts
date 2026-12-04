<#
.SYNOPSIS
    Runs an Ookla Speedtest from a client machine without installing anything.

.DESCRIPTION
    Downloads the official Ookla Speedtest CLI (Windows x64) into a temporary
    folder, runs one test, prints the results, and then deletes the temporary
    folder. Nothing is installed and nothing is left on the machine.

.PARAMETER Version
    Speedtest CLI version to download. Default: 1.2.0

.PARAMETER Json
    Print the results as JSON instead of the human-readable summary.

.PARAMETER Keep
    Keep the temporary folder after the test, for troubleshooting.

.EXAMPLE
    .\Invoke-Speedtest.ps1

.EXAMPLE
    .\Invoke-Speedtest.ps1 -Json | Out-File speedtest.json

.NOTES
    Running the test accepts Ookla's EULA and GDPR terms
    (https://www.speedtest.net/about/eula) for that run, so the CLI does not
    stop to wait for a prompt.
#>
[CmdletBinding()]
param(
    [string]$Version = '1.2.0',
    [switch]$Json,
    [switch]$Keep
)

$ErrorActionPreference = 'Stop'

# Windows PowerShell 5.1 on older builds can default to TLS 1.0/1.1, which
# install.speedtest.net rejects.
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$dir = Join-Path $env:TEMP ('ookla-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $dir | Out-Null

try {
    $zip = Join-Path $dir 'speedtest.zip'
    $uri = "https://install.speedtest.net/app/cli/ookla-speedtest-$Version-win64.zip"

    Write-Host "Downloading Speedtest CLI $Version..."
    $ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is much faster without the progress bar
    Invoke-WebRequest -UseBasicParsing -Uri $uri -OutFile $zip

    Expand-Archive -LiteralPath $zip -DestinationPath $dir

    $exe  = Join-Path $dir 'speedtest.exe'
    $cliArgs = @('--accept-license', '--accept-gdpr')
    if ($Json) { $cliArgs += @('--format', 'json') }

    Write-Host 'Running test...'
    & $exe @cliArgs
    if ($LASTEXITCODE -ne 0) { throw "speedtest.exe exited with code $LASTEXITCODE" }
}
finally {
    if (-not $Keep) {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    } else {
        Write-Host "Temporary files kept in $dir"
    }
}
