# Invoke-Speedtest

Runs an [Ookla Speedtest](https://www.speedtest.net/apps/cli) on a Windows client machine without installing anything. The script downloads the official Speedtest CLI into a temporary folder, runs one test, shows the results, and deletes the folder afterward.

Useful for checking a client's connection from an RMM shell or a remote session.

## Usage

From a copy of the script:

```powershell
.\Invoke-Speedtest.ps1
```

JSON output (to save in a ticket or parse later):

```powershell
.\Invoke-Speedtest.ps1 -Json | Out-File speedtest.json
```

If the execution policy blocks the script:

```powershell
powershell -ExecutionPolicy Bypass -File .\Invoke-Speedtest.ps1
```

### Paste-and-run version

When you can't copy a file to the machine, paste this into a PowerShell window:

```powershell
& {
    $ErrorActionPreference = 'Stop'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $dir = Join-Path $env:TEMP ('ookla-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir | Out-Null
    try {
        $zip = Join-Path $dir 'speedtest.zip'
        Write-Host 'Downloading Speedtest CLI...'
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri 'https://install.speedtest.net/app/cli/ookla-speedtest-1.2.0-win64.zip' -OutFile $zip
        Expand-Archive -LiteralPath $zip -DestinationPath $dir
        & (Join-Path $dir 'speedtest.exe') --accept-license --accept-gdpr
    } finally {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
```

## Parameters

| Parameter  | Default | What it does |
|------------|---------|--------------|
| `-Version` | `1.2.0` | Speedtest CLI version to download |
| `-Json`    | off     | Prints results as JSON |
| `-Keep`    | off     | Keeps the temporary folder for troubleshooting |

## Notes

- Requires Windows x64 and PowerShell 5.1 or later.
- Running the test accepts [Ookla's EULA](https://www.speedtest.net/about/eula) for that run, so the CLI doesn't stop at its first-run prompt.
- Results reflect the machine's own connection at that moment. Wi-Fi, VPN and other traffic on the network all affect the numbers.
