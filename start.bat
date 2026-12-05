@echo off
rem Double-click this file to open the V Rising server tool menu.
title V Rising Server Tool
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0vrising-tool.ps1"
if errorlevel 1 (
    echo.
    echo The tool stopped because of an error. Read the message above.
    pause
)
