@echo off
rem Runs the automated tests (uses a temporary fake repo; does not touch GitHub or the real server).
cd /d "%~dp0.."
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Import-Module Pester; $r = Invoke-Pester -Path '%~dp0' -PassThru; exit $r.FailedCount"
pause
