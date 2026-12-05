@echo off
rem Double-click this file to view and change the V Rising game settings.
title V Rising Game Settings
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0settings-tool.ps1"
if errorlevel 1 (
    echo.
    echo The tool stopped because of an error. Read the message above.
    pause
)
