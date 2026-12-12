@echo off
setlocal
rem CPU Optimization Lab - launcher. Read-only diagnostics; requests administrator rights.
cd /d "%~dp0"
net session >nul 2>&1
if %errorlevel% neq 0 (
  echo Requesting administrator rights...
  if "%~1"=="" (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  ) else (
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs"
  )
  exit /b
)
title CPU Optimization Lab
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Run-CPULab.ps1" %*
echo.
pause
