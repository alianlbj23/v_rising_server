@echo off
rem Double-click: shows the address friends must enter and who has connected (live).
title V Rising - Who is online
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0vrising-tool.ps1" -Watch
echo.
pause
