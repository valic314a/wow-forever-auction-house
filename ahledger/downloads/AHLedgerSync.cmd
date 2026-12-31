<# : AH Ledger Sync - double-click to run. Batch launcher below, PowerShell after it.
@echo off
set "AHL_SELF=%~f0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& ([ScriptBlock]::Create([IO.File]::ReadAllText($env:AHL_SELF))) %*"
exit /b %errorlevel%
#>
# ---------------------------------------------------------------------------
# AH Ledger Sync (single file), version 1.2.0
#
# Uploads the AH Ledger addon's saved data from this gaming PC to the upload
# service on the AI server over Tailscale, and downloads the AI server's market
# prices into the addon (AHLedgerPrices.lua) so they show in game after a
# /reload. Double-click this file for a menu.
# Settings and the upload token are saved for your Windows user in
# %LOCALAPPDATA%\AHLedgerSync (token: AHLEDGER_TOKEN user environment variable),
# so you never need to edit this file. Log: %LOCALAPPDATA%\AHLedgerSync\sync.log
#
# Command line (optional):  AHLedgerSync.cmd -Sync | -Prices | -Test | -SetToken |
#                           -Settings | -InstallTask | -RemoveTask  [-Force]
# ---------------------------------------------------------------------------
param(
  [switch]$Sync,
  [switch]$Test,
  [switch]$Prices,
  [switch]$SetToken,
  [switch]$Settings,
  [switch]$InstallTask,
  [switch]$RemoveTask,
  [switch]$Force,
  [switch]$Background
)

$ErrorActionPreference = "Stop"
$StateDir   = Join-Path $env:LOCALAPPDATA "AHLedgerSync"
$StateFile  = Join-Path $StateDir "state.json"
$ConfigFile = Join-Path $StateDir "config.json"
$LogFile    = Join-Path $StateDir "sync.log"
$TaskName   = "AH Ledger Sync"
$Self       = $env:AHL_SELF
$IntervalMin = 10
New-Item -ItemType Directory -Force -Path $StateDir | Out-Null

function Log([string]$text, [string]$color = "Gray") {
  $line = "{0}  {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $text
  if (-not $Background) { Write-Host $line -ForegroundColor $color }
  Add-Content -Path $LogFile -Value $line
}
function Ok([string]$t)   { Log $t "Green" }
function Warn([string]$t) { Log $t "Yellow" }
function Fail([string]$t) { Log "ERROR: $t" "Red" }

# --- Settings ----------------------------------------------------------------
function Find-WowRoot {
  $bases = @(
             "${env:ProgramFiles(x86)}\World of Warcraft", "$env:ProgramFiles\World of Warcraft")
  # Where Blizzard's installer says WoW is (usually points at _retail_ or a sibling).
  foreach ($key in @("HKLM:\SOFTWARE\WOW6432Node\Blizzard Entertainment\World of Warcraft",
                     "HKLM:\SOFTWARE\Blizzard Entertainment\World of Warcraft")) {
    $ip = (Get-ItemProperty -Path $key -Name InstallPath -ErrorAction SilentlyContinue).InstallPath
    if ($ip) { $bases += (Split-Path ($ip.TrimEnd('\')) -Parent); $bases += $ip.TrimEnd('\') }
  }
  foreach ($d in (Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)) {
    $bases += (Join-Path $d.Root "World of Warcraft")
    $bases += (Join-Path $d.Root "Games\World of Warcraft")
    $bases += (Join-Path $d.Root "Program Files (x86)\World of Warcraft")
    # Shallow look for any "World of Warcraft" folder up to three levels down.
    Get-ChildItem -Path $d.Root -Directory -Recurse -Depth 2 -Filter "World of Warcraft" -ErrorAction SilentlyContinue |
      ForEach-Object { $bases += $_.FullName }
  }
  foreach ($b in ($bases | Select-Object -Unique)) {
    if (-not (Test-Path $b)) { continue }
    foreach ($sub in (Get-ChildItem -Path $b -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "*forever*" })) {
      if (Test-Path (Join-Path $sub.FullName "WTF")) { return $sub.FullName }
    }
  }
  return $null
}

function Load-Config {
  $c = @{ WowRoot = $null; ServerUrl = "http://ai-server:8765"; House = 114 }
  if (Test-Path $ConfigFile) {
    $j = Get-Content $ConfigFile -Raw | ConvertFrom-Json
    if ($j.WowRoot)   { $c.WowRoot = $j.WowRoot }
    if ($j.ServerUrl) { $c.ServerUrl = $j.ServerUrl }
    if ($j.House)     { $c.House = [int]$j.House }
  }
  if (-not $c.WowRoot) {
    $found = Find-WowRoot
    if ($found) { $c.WowRoot = $found; Save-Config $c }
  }
  return $c
}

function Save-Config($c) {
  [pscustomobject]@{ WowRoot = $c.WowRoot; ServerUrl = $c.ServerUrl; House = $c.House } | ConvertTo-Json | Set-Content -Path $ConfigFile
}

function Edit-Settings($c) {
  Write-Host ""
  Write-Host "WoW Forever folder (the one that contains WTF and Interface)."
  Write-Host "  Current: $($c.WowRoot)"
  $v = Read-Host "  New value, or Enter to keep"
  if ($v) { $c.WowRoot = $v.Trim().Trim('"') }
  Write-Host "Upload service address on the AI server."
  Write-Host "  Current: $($c.ServerUrl)"
  $v = Read-Host "  New value (e.g. http://ai-server:8765 or http://100.x.y.z:8765), or Enter to keep"
  if ($v) { $c.ServerUrl = $v.Trim().TrimEnd('/') }
  Write-Host "Auction house to download prices for (114 = Horde Normal, 111 = Alliance Normal, 117 = Blackwater Normal,"
  Write-Host "  113 / 110 / 116 = Horde / Alliance / Blackwater PvP)."
  Write-Host "  Current: $($c.House)"
  $v = Read-Host "  New value, or Enter to keep"
  if ($v -match '^\s*\d+\s*$') { $c.House = [int]$v.Trim() }
  Save-Config $c
  Ok "Settings saved."
}

function Get-Token {
  $t = [Environment]::GetEnvironmentVariable("AHLEDGER_TOKEN", "User")
  if (-not $t) { $t = $env:AHLEDGER_TOKEN }
  return $t
}

function Set-Token {
  $secure = Read-Host "Paste the upload token (the part after AHLEDGER_TOKEN= in ahledger.env on the AI server)" -AsSecureString
  $plain = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
  $plain = $plain.Trim() -replace '^AHLEDGER_TOKEN=', ''
  if ($plain.Length -lt 16) { Fail "That token looks too short. Nothing saved."; return }
  [Environment]::SetEnvironmentVariable("AHLEDGER_TOKEN", $plain, "User")
  Ok "Token saved for Windows user $env:USERNAME."
}

# --- Errors in plain words -------------------------------------------------------
function Explain($err, $c) {
  $resp = $null
  if ($err.Exception.PSObject.Properties.Name -contains "Response") { $resp = $err.Exception.Response }
  $status = $null
  if ($resp -and $resp.StatusCode) { $status = [int]$resp.StatusCode }
  switch ($status) {
    401 { return "The AI server refused the token (401). Choose 'Set upload token' and paste the value after AHLEDGER_TOKEN= from ahledger.env on the AI server." }
    403 { return "The AI server only accepts Tailscale connections (403). In Settings, use the AI server's Tailscale name or 100.x.y.z address, and check Tailscale is connected on this PC." }
    400 { return "The AI server says the file isn't a valid AHLedger.lua (400). Log in to WoW, /reload, and try again." }
    500 { return "The AI server got the file but the import failed (500): $($err.ErrorDetails.Message)" }
  }
  $msg = $err.Exception.Message
  if ($msg -match "could not be resolved|No such host|remote name") {
    return "Can't find '$($c.ServerUrl)'. Check that Tailscale is installed and connected on both this PC and the AI server, or put the AI server's 100.x.y.z address in Settings."
  }
  if ($msg -match "refused|Unable to connect|No connection could be made|timed out|timeout|connection attempt failed") {
    return "Can't reach the upload service at $($c.ServerUrl). Check that Tailscale is connected on both machines and the service is running on the AI server (systemctl --user status ahledger). Details: $msg"
  }
  return $msg
}

# --- Sync -------------------------------------------------------------------------
function Invoke-Sync($c, [bool]$testOnly, [bool]$pricesOnly = $false) {
  $token = Get-Token
  if (-not $token) { Fail "No upload token saved yet. Choose 'Set upload token' first."; return $false }
  $headers = @{ "X-AHLedger-Token" = $token }

  if (-not $c.WowRoot -or -not (Test-Path (Join-Path $c.WowRoot "WTF\Account"))) {
    Fail "Can't find the WoW Forever folder ('$($c.WowRoot)'). Choose Settings and enter the folder that contains WTF and Interface."
    return $false
  }
  $accountsDir = Join-Path $c.WowRoot "WTF\Account"
  $files = @(Get-ChildItem -Path $accountsDir -Directory |
    ForEach-Object { Join-Path $_.FullName "SavedVariables\AHLedger.lua" } |
    Where-Object { Test-Path $_ })

  try {
    Log "Checking the AI service at $($c.ServerUrl) ..."
    $st = Invoke-RestMethod -Uri "$($c.ServerUrl)/status" -Headers $headers -TimeoutSec 15
    $t = $st.tables
    Ok ("Connected. The AI database holds {0} mail, {1} postings, {2} purchases, {3} searches, {4} full scans ({5} listings)." -f `
        $t.mail, $t.posts, $t.buys, $t.searches, $t.scans, $t.scan_rows)
  } catch {
    Fail (Explain $_ $c)
    return $false
  }
  $pricesOk = Update-Prices $c $headers $testOnly
  if ($pricesOnly) { return $pricesOk }

  if ($files.Count -eq 0) {
    Warn "No AHLedger.lua under $accountsDir yet. Log in to WoW with the addon enabled, then /reload or log out."
    return $true
  }

  if ($testOnly) {
    foreach ($f in $files) {
      $i = Get-Item $f
      Log ("Would send: {0} ({1:N0} KB, saved {2})" -f $f, ($i.Length / 1KB), $i.LastWriteTime)
    }
    Ok "Test passed."
    return $true
  }

  $state = @{}
  if (Test-Path $StateFile) {
    (Get-Content $StateFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $state[$_.Name] = $_.Value }
  }
  $sent = 0; $failed = 0
  foreach ($f in $files) {
    $i = Get-Item $f
    $account = Split-Path (Split-Path (Split-Path $f -Parent) -Parent) -Leaf
    $hash = (Get-FileHash $f -Algorithm SHA256).Hash
    if (-not $Force -and $state[$f] -eq $hash) {
      Log ("{0}: no new data since the last upload (file saved {1}). /reload in game to write new data." -f $account, $i.LastWriteTime)
      continue
    }
    Log ("{0}: uploading {1:N0} KB (saved {2}) ..." -f $account, ($i.Length / 1KB), $i.LastWriteTime)
    $tmp = Join-Path $StateDir "upload.lua"
    Copy-Item $f $tmp -Force   # WoW may rewrite the file while we read it
    try {
      $label = [Uri]::EscapeDataString($account)
      $r = Invoke-RestMethod -Uri "$($c.ServerUrl)/upload?name=$label" -Method Post -Headers $headers `
        -InFile $tmp -ContentType "text/plain" -TimeoutSec 300
      $state[$f] = $hash
      $sent++
      $parts = @()
      foreach ($p in $r.imported.PSObject.Properties) { $parts += "$($p.Value) $($p.Name)" }
      $what = if ($parts.Count) { $parts -join ", " } else { "nothing new" }
      Ok ("{0}: uploaded and imported: {1}." -f $account, $what)
    } catch {
      $failed++
      Fail ("{0}: {1}" -f $account, (Explain $_ $c))
    } finally {
      Remove-Item $tmp -ErrorAction SilentlyContinue
    }
  }
  $state | ConvertTo-Json | Set-Content -Path $StateFile
  if ($failed -gt 0) { return $false }
  if ($sent -eq 0) { Ok "Nothing new to upload." } else { Ok "Done: $sent file(s) uploaded." }
  return $true
}

# --- Prices from the AI server into the addon ----------------------------------------------
function Update-Prices($c, $headers, [bool]$testOnly) {
  $addonDir = Join-Path $c.WowRoot "Interface\AddOns\AHLedger"
  if (-not (Test-Path $addonDir)) {
    Warn "The AH Ledger addon isn't installed at $addonDir, so prices can't be saved for it."
    return $false
  }
  $target = Join-Path $addonDir "AHLedgerPrices.lua"
  if ($testOnly) { Log "Would save AI prices to $target"; return $true }
  try {
    $r = Invoke-WebRequest -Uri "$($c.ServerUrl)/prices?house=$($c.House)" -Headers $headers -UseBasicParsing -TimeoutSec 120
  } catch {
    Fail ("Prices: " + (Explain $_ $c))
    return $false
  }
  $text = $r.Content
  if ($text -is [byte[]]) { $text = [Text.Encoding]::UTF8.GetString($text) }
  if ($text -notmatch 'AHLedgerPrices') { Fail "Prices: the AI server sent something that isn't a price file."; return $false }
  $items = ($r.Headers["X-AHLedger-Items"] | Select-Object -First 1)
  $crafts = ($r.Headers["X-AHLedger-Crafts"] | Select-Object -First 1)
  $snap = ($r.Headers["X-AHLedger-Snapshot"] | Select-Object -First 1)
  $when = if ($snap) { [DateTimeOffset]::FromUnixTimeSeconds([int64]$snap).LocalDateTime.ToString("g") } else { "?" }
  $old = if (Test-Path $target) { [IO.File]::ReadAllText($target) } else { "" }
  if ($old -eq $text) {
    Log ("Prices: already up to date (auction data from {0})." -f $when)
    return $true
  }
  $tmp = "$target.part"
  [IO.File]::WriteAllText($tmp, $text, (New-Object Text.UTF8Encoding $false))
  Move-Item -Path $tmp -Destination $target -Force
  Ok ("Prices saved: {0:N0} items, {1:N0} crafts, auction data from {2}. Type /reload in game to see them." -f `
      [int]$items, [int]$crafts, $when)
  return $true
}

# --- Background task ------------------------------------------------------------------
function Install-Task {
  if (-not $Self) { Fail "Can't tell where this file is. Run it by double-clicking it."; return }
  $cmd = "& ([ScriptBlock]::Create([IO.File]::ReadAllText('$($Self -replace "'", "''")'))) -Sync -Background"
  $action = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -Command `"$cmd`""
  $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $IntervalMin)
  $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
  Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $set `
    -Description "Uploads AH Ledger data to the AI server over Tailscale" -Force | Out-Null
  Ok "Background sync on: every $IntervalMin minutes. Keep this file at $Self (the task runs it from there)."
}

function Remove-Task {
  Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
  Ok "Background sync off."
}

# --- Main ---------------------------------------------------------------------------------
try {
  $cfg = Load-Config
  if ($Background) { [void](Invoke-Sync $cfg $false); exit 0 }

  if ($SetToken)    { Set-Token }
  if ($Settings)    { Edit-Settings $cfg }
  if ($InstallTask) { Install-Task }
  if ($RemoveTask)  { Remove-Task }
  if ($Test)        { [void](Invoke-Sync $cfg $true) }
  if ($Prices)      { [void](Invoke-Sync $cfg $false $true) }
  if ($Sync)        { [void](Invoke-Sync $cfg $false) }

  if (-not ($SetToken -or $Settings -or $InstallTask -or $RemoveTask -or $Test -or $Sync -or $Prices)) {
    # Menu
    if (-not (Get-Token)) {
      Warn "First run: no upload token saved yet."
      Set-Token
    }
    if (-not $cfg.WowRoot) {
      Warn "Couldn't find your WoW Forever folder automatically."
      Edit-Settings $cfg
    }
    while ($true) {
      $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
      Write-Host ""
      Write-Host "=== AH Ledger Sync ===" -ForegroundColor Cyan
      Write-Host "  WoW folder : $($cfg.WowRoot)"
      Write-Host "  AI service : $($cfg.ServerUrl)"
      Write-Host "  Prices for : auction house $($cfg.House)"
      Write-Host ("  Background : {0}" -f $(if ($task) { "on, every $IntervalMin minutes" } else { "off" }))
      Write-Host ""
      Write-Host "  1  Sync now (upload your data, download prices)"
      Write-Host "  2  Test connection"
      Write-Host "  3  Set upload token"
      Write-Host "  4  Settings (WoW folder, AI address, auction house)"
      Write-Host ("  5  Turn background sync {0}" -f $(if ($task) { "off" } else { "on" }))
      Write-Host "  6  Open the log"
      Write-Host "  7  Download prices only"
      Write-Host "  Q  Quit"
      $choice = (Read-Host "Choose").Trim().ToUpper()
      switch ($choice) {
        "1" { [void](Invoke-Sync $cfg $false) }
        "2" { [void](Invoke-Sync $cfg $true) }
        "3" { Set-Token }
        "4" { Edit-Settings $cfg }
        "5" { if ($task) { Remove-Task } else { Install-Task } }
        "6" { if (Test-Path $LogFile) { notepad.exe $LogFile } else { Warn "No log yet." } }
        "7" { [void](Invoke-Sync $cfg $false $true) }
        "Q" { exit 0 }
        ""  { }
        default { Warn "Type 1-7 or Q." }
      }
    }
  } else {
    Write-Host ""
    Read-Host "Press Enter to close"
  }
}
catch {
  Fail $_.Exception.Message
  if (-not $Background) { Write-Host ""; Read-Host "Press Enter to close" }
  exit 1
}
