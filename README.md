# msp-scripts

PowerShell scripts for day-to-day MSP work on client machines. Each script lives in its own folder with a README.

| Script | What it does |
|--------|--------------|
| [speedtest](speedtest/) | Runs an Ookla Speedtest on a Windows machine without installing anything, then cleans up |

## Running a script

Copy the script to the machine and run it from PowerShell. If the execution policy blocks it:

```powershell
powershell -ExecutionPolicy Bypass -File .\Script-Name.ps1
```

Read a script before running it on a client machine.
