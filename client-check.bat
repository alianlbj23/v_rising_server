@echo off
rem Double-click before joining: checks Tailscale, the host and the server, then tells you what to type in game.
title V Rising - Connection check
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0client-check.ps1"
echo.
pause
