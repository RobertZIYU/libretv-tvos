@echo off
cd /d "%~dp0"
title LibreTV
if not exist "node\node.exe" (
  echo Please extract the whole zip first, then run START.bat from the extracted folder.
  pause
  exit /b 1
)
"node\node.exe" launcher.js
if errorlevel 1 pause
