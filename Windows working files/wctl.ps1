# wctl.ps1 — control the Windows screen-as-context watcher.
#
# Mirrors the Mac `wctl` bash script. Usage:
#
#   .\wctl.ps1 start                    # 3s interval, follow active window
#   .\wctl.ps1 start -Interval 5        # 5s interval
#   .\wctl.ps1 start -PinApp chrome     # pin to a process name or window-title substring
#   .\wctl.ps1 start -Region "1100,220,800,400"
#   .\wctl.ps1 status
#   .\wctl.ps1 tail 100
#   .\wctl.ps1 stop
#   .\wctl.ps1 clear
#
# The daemon writes to .\.screen-context\ under this script's directory unless
# you pass -Project <path>.

param(
    [Parameter(Position = 0, Mandatory = $true)]
    [ValidateSet("start", "stop", "status", "tail", "clear", "help")]
    [string]$Command,

    [Parameter(Position = 1)]
    [string]$TailLines = "50",

    [string]$Project,
    [double]$Interval = 3.0,
    [string]$PinApp,
    [string]$Region
)

$ErrorActionPreference = "Stop"
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path

# Project root for daemon output. Default to script dir if not specified.
if ([string]::IsNullOrEmpty($Project)) {
    $Project = $Here
}

$Ctx = Join-Path $Project ".screen-context"
$PidFile = Join-Path $Ctx "daemon.pid"
$DaemonLog = Join-Path $Ctx "daemon.log"
$OcrLog = Join-Path $Ctx "ocr.log"
$WatcherScript = Join-Path $Here "watcher_win.py"

# Find a python: prefer the shared user venv, fall back to a project .venv, then system.
function Resolve-Python {
    $sharedVenv = Join-Path $HOME ".screen-as-context\venv\Scripts\python.exe"
    if (Test-Path $sharedVenv) { return $sharedVenv }
    $projectVenv = Join-Path $Project ".venv\Scripts\python.exe"
    if (Test-Path $projectVenv) { return $projectVenv }
    $sysPy = (Get-Command python -ErrorAction SilentlyContinue)
    if ($null -ne $sysPy) { return $sysPy.Source }
    $sysPy3 = (Get-Command python3 -ErrorAction SilentlyContinue)
    if ($null -ne $sysPy3) { return $sysPy3.Source }
    throw "Could not find python. Install Python 3.10+ or create the shared venv at ~/.screen-as-context/venv."
}

function Is-Running {
    if (-not (Test-Path $PidFile)) { return $false }
    $thePid = (Get-Content $PidFile -ErrorAction SilentlyContinue | Select-Object -First 1)
    if ([string]::IsNullOrWhiteSpace($thePid)) { return $false }
    return $null -ne (Get-Process -Id $thePid -ErrorAction SilentlyContinue)
}

function Cmd-Start {
    if (Is-Running) {
        $thePid = Get-Content $PidFile
        Write-Host "watcher already running (pid $thePid)"
        exit 1
    }
    if (Test-Path $PidFile) { Remove-Item $PidFile -Force }
    New-Item -ItemType Directory -Force -Path $Ctx | Out-Null

    $py = Resolve-Python
    $args = @($WatcherScript, "--project", $Project, "--interval", $Interval)
    if (-not [string]::IsNullOrEmpty($PinApp)) {
        $args += @("--pin-app", $PinApp)
    }
    if (-not [string]::IsNullOrEmpty($Region)) {
        $args += @("--region", $Region)
    }

    # Spawn detached, redirect both stdout + stderr to daemon.log.
    $proc = Start-Process -FilePath $py -ArgumentList $args `
                          -RedirectStandardOutput $DaemonLog `
                          -RedirectStandardError $DaemonLog `
                          -WindowStyle Hidden `
                          -PassThru
    Start-Sleep -Milliseconds 400
    if ($null -eq $proc -or $proc.HasExited) {
        Write-Host "watcher failed to start — see $DaemonLog"
        exit 1
    }
    Write-Host "watcher started (pid $($proc.Id), interval ${Interval}s)"
}

function Cmd-Stop {
    if (-not (Is-Running)) {
        Write-Host "watcher not running"
        if (Test-Path $PidFile) { Remove-Item $PidFile -Force }
        return
    }
    $thePid = [int](Get-Content $PidFile)
    # Send Ctrl+Break which Python receives as SIGBREAK; the watcher's signal
    # handler cleans up. If the process ignores it, fall back to terminate.
    try {
        Stop-Process -Id $thePid -ErrorAction Stop
    } catch {
        Stop-Process -Id $thePid -Force -ErrorAction SilentlyContinue
    }
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Milliseconds 200
        if (-not (Get-Process -Id $thePid -ErrorAction SilentlyContinue)) { break }
    }
    if (Test-Path $PidFile) { Remove-Item $PidFile -Force }
    Write-Host "watcher stopped"
}

function Cmd-Status {
    if (Is-Running) {
        $thePid = Get-Content $PidFile
        $lines = if (Test-Path $OcrLog) { (Get-Content $OcrLog).Count } else { 0 }
        $last = if (Test-Path (Join-Path $Ctx "latest.txt")) {
            (Get-Item (Join-Path $Ctx "latest.txt")).LastWriteTime.ToString("HH:mm:ss")
        } else { "—" }
        Write-Host "running   pid=$thePid  ocr.log lines=$lines  last tick=$last"
    } else {
        Write-Host "stopped"
    }
}

function Cmd-Tail {
    if (-not (Test-Path $OcrLog)) { Write-Host "no ocr.log yet"; return }
    Get-Content $OcrLog -Tail ([int]$TailLines)
}

function Cmd-Clear {
    if (Test-Path $OcrLog) { Clear-Content $OcrLog }
    Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $Ctx "latest.txt")
    Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $Ctx "latest.png")
    Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $Ctx ".hook-cursor")
    Remove-Item -Force -Recurse -ErrorAction SilentlyContinue (Join-Path $Ctx "keyframes\*.png")
    Write-Host "cleared"
}

function Cmd-Help {
    @"
Usage: .\wctl.ps1 <command> [options]

  start [-Interval N] [-PinApp <name>] [-Region "x,y,w,h"] [-Project <path>]
        Start the watcher. Default interval 3s, default target follows the
        foreground window. -PinApp matches a process name (e.g. 'chrome',
        'studio64') or a window-title substring.
  stop                 Stop the watcher.
  status               Show daemon state.
  tail [N]             Print the last N lines of ocr.log (default 50).
  clear                Wipe ocr.log + latest.* + keyframes.
  help                 Show this message.
"@
}

switch ($Command) {
    "start"  { Cmd-Start }
    "stop"   { Cmd-Stop }
    "status" { Cmd-Status }
    "tail"   { Cmd-Tail }
    "clear"  { Cmd-Clear }
    "help"   { Cmd-Help }
}
