@echo off
cd /d "%~dp0"
if not exist "tools\install.ps1" (
  echo Please extract the whole zip first, then run INSTALL.bat from the extracted folder.
  pause
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0tools\install.ps1"
if errorlevel 1 pause
