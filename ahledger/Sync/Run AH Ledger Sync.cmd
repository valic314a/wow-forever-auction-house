@echo off
rem Version 1.0.1. Double-click to upload AH Ledger data to the AI server now. The window stays open so you can read the result.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0AHLedgerSync.ps1" -Pause %*
