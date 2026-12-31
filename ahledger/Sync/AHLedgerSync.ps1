<#
.NOTES
  Version 1.1.0

.SYNOPSIS
  Uploads the AH Ledger addon's SavedVariables file from this gaming PC to the
  upload service on the AI server over Tailscale.

.DESCRIPTION
  WoW writes WTF\Account\<ACCOUNT>\SavedVariables\AHLedger.lua when you log out
  or type /reload. This script finds that file for every account and, if it
  changed since the last run, sends it over HTTP to ahledger_server.py on the
  AI server, which imports it right away. No SSH needed.

  The upload token is read from the AHLEDGER_TOKEN environment variable. Set it
  once with:  .\AHLedgerSync.ps1 -SetToken

  Double-click "Run AH Ledger Sync.cmd" to run it with the window kept open
  (-Pause) so you can read the result. Everything is also written to
  %LOCALAPPDATA%\AHLedgerSync\sync.log.

.EXAMPLE
  .\AHLedgerSync.ps1 -SetToken       # store the token (same one as on the AI server)
  .\AHLedgerSync.ps1 -Test           # check the AI service and show what it would send
  .\AHLedgerSync.ps1                 # one sync now
  .\AHLedgerSync.ps1 -Force          # send even if the file hasn't changed
  .\AHLedgerSync.ps1 -InstallTask    # run every 10 minutes in the background
  .\AHLedgerSync.ps1 -RemoveTask     # stop the background task
#>
param(
  [switch]$Test,
  [switch]$SetToken,
  [switch]$InstallTask,
  [switch]$RemoveTask,
  [switch]$Force,
  [switch]$Pause
)

# ----------------------------------------------------------------------------
# Settings: change these to match your setup
# ----------------------------------------------------------------------------
$WowRoot     = "C:\Program Files (x86)\World of Warcraft\_forever_"   # folder that holds WTF and Interface
$ServerUrl   = "http://ai-server:8765"   # AI server's Tailscale name (or 100.x.y.z address) and port
$IntervalMin = 10                        # how often the background task runs
# ----------------------------------------------------------------------------

$ErrorActionPreference = "Stop"
$StateDir  = Join-Path $env:LOCALAPPDATA "AHLedgerSync"
$StateFile = Join-Path $StateDir "state.json"
$LogFile   = Join-Path $StateDir "sync.log"
$TaskName  = "AH Ledger Sync"

New-Item -ItemType Directory -Force -Path $StateDir | Out-Null

function Log([string]$text, [string]$color = "Gray") {
  $line = "{0}  {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $text
  Write-Host $line -ForegroundColor $color
  Add-Content -Path $LogFile -Value $line
}

function Ok([string]$text)   { Log $text "Green" }
function Warn([string]$text) { Log $text "Yellow" }
function Fail([string]$text) { Log "ERROR: $text" "Red" }

function Finish([int]$code) {
  if ($Pause) {
    Write-Host ""
    Write-Host "Log: $LogFile"
    Read-Host "Press Enter to close"
  }
  exit $code
}

# Turn a web error into a sentence that says what to fix.
function Explain($err) {
  $resp = $null
  if ($err.Exception.PSObject.Properties.Name -contains "Response") { $resp = $err.Exception.Response }
  $status = $null
  if ($resp -and $resp.StatusCode) { $status = [int]$resp.StatusCode }
  switch ($status) {
    401 { return "The AI server refused the token (401). Run .\AHLedgerSync.ps1 -SetToken and paste the value after AHLEDGER_TOKEN= from ahledger.env on the AI server." }
    403 { return "The AI server only accepts Tailscale connections (403). Make sure `$ServerUrl uses the AI server's Tailscale name or 100.x.y.z address, and that Tailscale is connected on this PC." }
    400 { return "The AI server says the file isn't a valid AHLedger.lua (400). Log in, /reload, and try again." }
    500 { return "The AI server got the file but the import failed (500): $($err.ErrorDetails.Message)" }
  }
  $msg = $err.Exception.Message
  if ($msg -match "could not be resolved|No such host|remote name") {
    return "Can't find '$ServerUrl'. Check that Tailscale is installed and connected on both this PC and the AI server (tailscale status), or put the AI server's 100.x.y.z address in `$ServerUrl."
  }
  if ($msg -match "actively refused|Unable to connect|timed out|timeout|connection attempt failed") {
    return "Can't reach the upload service at $ServerUrl. Check that Tailscale is connected on both machines and the service is running on the AI server (systemctl --user status ahledger). Details: $msg"
  }
  return $msg
}

try {
  if ($SetToken) {
    $secure = Read-Host "Paste the upload token (the part after AHLEDGER_TOKEN= in ahledger.env on the AI server)" -AsSecureString
    $plain = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
    $plain = $plain.Trim() -replace '^AHLEDGER_TOKEN=', ''
    if ($plain.Length -lt 16) { Fail "That token looks too short. Nothing saved."; Finish 1 }
    [Environment]::SetEnvironmentVariable("AHLEDGER_TOKEN", $plain, "User")
    Ok "Saved the token for Windows user $env:USERNAME. Next: .\AHLedgerSync.ps1 -Test"
    Finish 0
  }

  if ($RemoveTask) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Ok "Removed scheduled task '$TaskName'."
    Finish 0
  }

  if ($InstallTask) {
    $script = $MyInvocation.MyCommand.Path
    $action = New-ScheduledTaskAction -Execute "powershell.exe" `
      -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$script`""
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
      -RepetitionInterval (New-TimeSpan -Minutes $IntervalMin)
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew `
      -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
      -Description "Uploads AH Ledger SavedVariables to the AI server over Tailscale" -Force | Out-Null
    Ok "Installed scheduled task '$TaskName' (every $IntervalMin minutes, as $env:USERNAME)."
    Finish 0
  }

  # Read the token fresh from the registry, so a new window isn't needed after -SetToken.
  $Token = [Environment]::GetEnvironmentVariable("AHLEDGER_TOKEN", "User")
  if (-not $Token) { $Token = $env:AHLEDGER_TOKEN }
  if (-not $Token) {
    Fail "No upload token saved yet. Run: .\AHLedgerSync.ps1 -SetToken"
    Finish 1
  }
  $Headers = @{ "X-AHLedger-Token" = $Token }

  # --- Find the SavedVariables files ----------------------------------------
  $accountsDir = Join-Path $WowRoot "WTF\Account"
  if (-not (Test-Path $accountsDir)) {
    Fail "Can't find '$accountsDir'. Open this script in Notepad and set `$WowRoot to your WoW Forever folder (the one that contains WTF and Interface)."
    Finish 1
  }
  $files = @(Get-ChildItem -Path $accountsDir -Directory |
    ForEach-Object { Join-Path $_.FullName "SavedVariables\AHLedger.lua" } |
    Where-Object { Test-Path $_ })

  Log "Checking the AI service at $ServerUrl ..."
  $status = Invoke-RestMethod -Uri "$ServerUrl/status" -Headers $Headers -TimeoutSec 15
  $t = $status.tables
  Ok ("Connected. The AI database holds {0} mail, {1} postings, {2} purchases, {3} searches, {4} full scans ({5} listings)." -f `
      $t.mail, $t.posts, $t.buys, $t.searches, $t.scans, $t.scan_rows)

  if ($files.Count -eq 0) {
    Warn "No AHLedger.lua found under $accountsDir yet. Log in with the addon enabled, then /reload or log out."
    Finish 0
  }

  if ($Test) {
    foreach ($f in $files) {
      $item = Get-Item $f
      Log ("Would send: {0} ({1:N0} KB, saved {2})" -f $f, ($item.Length / 1KB), $item.LastWriteTime)
    }
    Ok "Test passed. Run without -Test to upload."
    Finish 0
  }

  $state = @{}
  if (Test-Path $StateFile) {
    (Get-Content $StateFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $state[$_.Name] = $_.Value }
  }

  # --- Upload changed files -------------------------------------------------
  $sent = 0
  $failed = 0
  foreach ($f in $files) {
    $item = Get-Item $f
    $account = Split-Path (Split-Path (Split-Path $f -Parent) -Parent) -Leaf
    $hash = (Get-FileHash $f -Algorithm SHA256).Hash
    if (-not $Force -and $state[$f] -eq $hash) {
      Log ("{0}: unchanged since the last upload (saved {1}). /reload in game to write new data, or use -Force." -f $account, $item.LastWriteTime)
      continue
    }

    Log ("{0}: uploading {1:N0} KB (saved {2}) ..." -f $account, ($item.Length / 1KB), $item.LastWriteTime)
    # Copy first: WoW may rewrite the file while we read it.
    $tmp = Join-Path $StateDir "upload.lua"
    Copy-Item $f $tmp -Force
    try {
      $label = [Uri]::EscapeDataString($account)
      $result = Invoke-RestMethod -Uri "$ServerUrl/upload?name=$label" -Method Post -Headers $Headers `
        -InFile $tmp -ContentType "text/plain" -TimeoutSec 300
      $state[$f] = $hash
      $sent++
      $parts = @()
      foreach ($p in $result.imported.PSObject.Properties) { $parts += "$($p.Value) $($p.Name)" }
      $what = if ($parts.Count) { $parts -join ", " } else { "nothing new" }
      Ok ("{0}: uploaded and imported: {1}." -f $account, $what)
    } catch {
      $failed++
      Fail ("{0}: {1}" -f $account, (Explain $_))
    } finally {
      Remove-Item $tmp -ErrorAction SilentlyContinue
    }
  }

  $state | ConvertTo-Json | Set-Content -Path $StateFile
  if ($failed -gt 0) { Finish 1 }
  if ($sent -eq 0) { Ok "Nothing to upload." } else { Ok "Done: $sent file(s) uploaded." }
  Finish 0
}
catch {
  Fail (Explain $_)
  Finish 1
}
