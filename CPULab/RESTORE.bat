@echo off
setlocal
rem CPU Optimization Lab - restore all changes from the journal (power plan, process placement, ETW).
cd /d "%~dp0"
net session >nul 2>&1
if %errorlevel% neq 0 (
  echo Requesting administrator rights...
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
title CPU Optimization Lab - restore
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Restore-All.ps1"
echo.
pause
