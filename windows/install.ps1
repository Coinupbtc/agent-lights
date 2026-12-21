# Agent Lights, Windows side: the pill. From the repo folder (the Linux installer prints this line for you):
#   powershell -ExecutionPolicy Bypass -File .\windows\install.ps1 -Server <host> -Token <token> -SshHost <you@host>
# Or with ONE command from anywhere on Windows 10/11 (no ZIP download needed):
#   irm https://raw.githubusercontent.com/Coinupbtc/agent-lights/main/windows/install.ps1 | iex
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Coinupbtc/agent-lights/main/windows/install.ps1))) -Server <host> -Token <token> -SshHost <you@host>
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Coinupbtc/agent-lights/main/windows/install.ps1))) -Local
# Re-run without arguments after an update: the saved settings are kept.
# Touches only: %LOCALAPPDATA%\AgentLights (the pill), %APPDATA%\AgentLights (settings, position, log) and a
# Startup-folder shortcut. No SSH keys, SSH config or Windows Terminal settings are changed.
param(
    [string]$Server = "",       # agent machine address(es): host, host:port or a full URL; comma-separated
    [string]$Token = "",        # contents of ~/.config/agent-lights/token on the agent machine
    [string]$SshHost = "",      # what you type after `ssh` to reach it, e.g. you@192.168.1.20
    [string]$OpenCmd = "",      # default ~/.local/bin/agent-lights-open
    [string]$TermProfile = "",  # a Windows Terminal profile name; empty = your default profile
    [switch]$Local,             # same-PC setup: server 127.0.0.1:8777, token auto-read from ~/.config/agent-lights/token
    [string]$RepoRef = "main"   # branch/tag used when self-bootstrapping (piped installs)
)
$ErrorActionPreference = "Stop"
# Self-bootstrap: when piped to `iex` or invoked via ScriptBlock::Create there is no script file on disk.
$piped = [string]::IsNullOrEmpty($MyInvocation.MyCommand.Path)
$src  = if ($piped) { "" } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$dest = Join-Path $env:LOCALAPPDATA "AgentLights"
$cfgDir = Join-Path $env:APPDATA "AgentLights"
$cfgFile = Join-Path $cfgDir "config.json"

$needDownload = $piped -or -not (Test-Path (Join-Path $src "AgentLights.ps1"))
if ($needDownload) {
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    $pillUrl = "https://raw.githubusercontent.com/Coinupbtc/agent-lights/$RepoRef/windows/AgentLights.ps1"
    $tmpPill = Join-Path $env:TEMP "AgentLights.ps1"
    Invoke-WebRequest -Uri $pillUrl -OutFile $tmpPill -UseBasicParsing
    $pillText = Get-Content -Raw $tmpPill
    if (-not $pillText -or $pillText -notmatch "AgentLightsPill") {
        throw "Downloaded AgentLights.ps1 looks wrong (empty or missing AgentLightsPill). Check your connection and -RepoRef ('$RepoRef')."
    }
    $src = $env:TEMP
}

# -Local: same-PC setup. Default the server.
if ($Local -and -not $Server) { $Server = "127.0.0.1:8777" }

# Zero-friction first run: bare `irm ... | iex` with nothing saved yet walks the user to a working pill.
$savedCfg = $null
if (Test-Path $cfgFile) {
    try { $savedCfg = Get-Content -Raw $cfgFile | ConvertFrom-Json } catch { }
}
$hasSaved = $savedCfg -and $savedCfg.server -and $savedCfg.token
if (-not $Server -and -not $Local -and -not $hasSaved -and [Environment]::UserInteractive) {
    Write-Host "Agent Lights first-time setup (press Enter to accept the defaults):" -ForegroundColor Cyan
    $inServer = Read-Host "  Agent machine address (host, host:port or full URL) [127.0.0.1:8777 for same PC/WSL]"
    if ($inServer) { $Server = $inServer.Trim() } else { $Server = "127.0.0.1:8777" }
}

# Only auto-read a local/WSL token when targeting localhost/127.0.0.1 (never hijack a remote server's token).
$isLocalTarget = $Local -or ($Server -match "^(https?://)?(localhost|127\.0\.0\.1)(:\d+)?(/|$)")
if (-not $Token -and $isLocalTarget) {
    $tokPath = Join-Path $env:USERPROFILE ".config\agent-lights\token"
    if (Test-Path $tokPath) {
        try { $Token = (Get-Content -Raw $tokPath).Trim() } catch { }
    } elseif (Get-Command wsl.exe -ErrorAction SilentlyContinue) {
        try {
            $wslTok = (& wsl.exe cat ~/.config/agent-lights/token 2>$null)
            if ($LASTEXITCODE -eq 0 -and $wslTok) { $Token = ([string]$wslTok).Trim() }
        } catch { }
    }
}
if (-not $Token -and -not $hasSaved -and [Environment]::UserInteractive) {
    $inToken = Read-Host "  Token (contents of ~/.config/agent-lights/token on the agent machine; Enter to skip)"
    if ($inToken) { $Token = $inToken.Trim() }
}

if (-not (Get-Command wt.exe -ErrorAction SilentlyContinue)) {
    Write-Host "Windows Terminal (wt.exe) was not found. Install it from the Microsoft Store, then run this again." -ForegroundColor Yellow
}

# 1) settings: keep what's saved, overwrite only what was passed
New-Item -ItemType Directory -Force $cfgDir | Out-Null
$cfg = [ordered]@{ server = ""; token = ""; sshHost = ""; openCmd = ""; termProfile = "" }
if (Test-Path $cfgFile) {
    try {
        $old = Get-Content -Raw $cfgFile | ConvertFrom-Json
        foreach ($k in @($cfg.Keys)) { if ($old.$k) { $cfg[$k] = [string]$old.$k } }
    } catch { Write-Host "  (couldn't read the old config.json, starting fresh)" }
}
if ($Server)      { $cfg.server = $Server }
if ($Token)       { $cfg.token = $Token.Trim() }
if ($SshHost)     { $cfg.sshHost = $SshHost }
if ($OpenCmd)     { $cfg.openCmd = $OpenCmd }
if ($TermProfile) { $cfg.termProfile = $TermProfile }
($cfg | ConvertTo-Json) | Set-Content -Encoding UTF8 $cfgFile
if (-not $cfg.server -or -not $cfg.token) {
    Write-Host "[1/4] settings saved, but -Server and -Token are still missing: the pill will say 'not set up'." -ForegroundColor Yellow
} else {
    Write-Host "[1/4] settings saved: $cfgFile (server $($cfg.server), ssh $($cfg.sshHost))"
}

# 2) copy the pill
New-Item -ItemType Directory -Force $dest | Out-Null
Copy-Item (Join-Path $src "AgentLights.ps1") $dest -Force
Write-Host "[2/4] pill copied to $dest"

# 3) start with Windows
$startup = [Environment]::GetFolderPath("Startup")
$ws = New-Object -ComObject WScript.Shell
$lnk = $ws.CreateShortcut((Join-Path $startup "Agent Lights.lnk"))
$lnk.TargetPath = "powershell.exe"
$lnk.Arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$dest\AgentLights.ps1`""
$lnk.WindowStyle = 7
$lnk.Save()
Write-Host "[3/4] starts automatically when you log in"

# 4) (re)launch now
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
  Where-Object { $_.CommandLine -like "*AgentLights.ps1*" -and $_.ProcessId -ne $PID } |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
$log = Join-Path $cfgDir "pill.log"
$mark = 0; if (Test-Path $log) { $mark = (Get-Item $log).Length }
$p = Start-Process powershell.exe -WindowStyle Hidden -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$dest\AgentLights.ps1`""
# wait for the pill's first word (it compiles itself first, a few seconds): connected, can't reach, or could not start
$said = ""
for ($i = 0; $i -lt 40 -and $said -notmatch "connected to|can't reach|could not start|stopped \("; $i++) {
    Start-Sleep -Milliseconds 500
    if ($p.HasExited) { Start-Sleep -Milliseconds 500 }
    try {
        $fs = [IO.File]::Open($log, 'Open', 'Read', 'ReadWrite')
        if ($fs.Length -lt $mark) { $mark = 0 }
        [void]$fs.Seek($mark, 'Begin'); $sr = New-Object IO.StreamReader($fs); $said = $sr.ReadToEnd(); $sr.Close()
    } catch { }
    if ($p.HasExited) { break }
}
$last = (($said -split "`r?`n") | Where-Object { $_ -match "connected to|can't reach|could not start|stopped \(|crash" } | Select-Object -Last 1)
if ($said -match "connected to") {
    Write-Host "[4/4] pill running and connected ($($last.Substring([Math]::Min(21, $last.Length))))" -ForegroundColor Green
} elseif ($said -match "can't reach") {
    Write-Host "[4/4] pill running, but it $($last.Substring([Math]::Min(21, $last.Length)))" -ForegroundColor Yellow
    Write-Host "      Check -Server (and Tailscale), or the token. It keeps trying every 2 s. Log: $log" -ForegroundColor Yellow
} elseif ($said -match "could not start|stopped \(|crash" -or $p.HasExited) {
    Write-Host "[4/4] the pill failed to start. What it said:" -ForegroundColor Red
    Write-Host $said
    Write-Host "      Full log: $log" -ForegroundColor Red
} else {
    Write-Host "[4/4] pill started, no word from it yet. Log: $log" -ForegroundColor Yellow
}
Write-Host "      One dot per agent session in a terminal tab (top-right, clear of the window Close button). Hover a dot for details."
Write-Host ""
Write-Host "Click the pill = your terminal on top; your game keeps the keyboard and its sound. Click into the terminal to type."
Write-Host "Click the pill again = tuck it away (the keyboard goes back to your game). Drag = move."
Write-Host "Right-click a dot = 1-click Open or Close for that session, plus Quick close, Close terminal window, Terminal transparency & scale, and Rave Neon / Classic pill styles."
Write-Host "Ctrl+Wheel over the pill = live terminal transparency; Shift+Wheel = live terminal scale; Alt+Wheel = pill tint."
Write-Host "Games: use borderless / windowed fullscreen. Nothing can draw over exclusive fullscreen."
Write-Host ""
Write-Host "Re-run anytime to update the pill: saved settings are kept. Same PC? Add -Local. Remote? Pass -Server/-Token/-SshHost."