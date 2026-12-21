@echo off
setlocal
cd /d "%~dp0"
rem ZCode ends every process it started when it quits, so the overlay cannot be repaired
rem from inside ZCode. This launcher repairs it (only when needed) and then opens ZCode.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" -Action ensure -NoPause
exit /b %ERRORLEVEL%
