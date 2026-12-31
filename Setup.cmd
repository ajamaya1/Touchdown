@echo off
rem Starts Touchdown setup. Double-click it, or run it with -Check, -Update or -Remove.
setlocal
set "TD_HERE=%~dp0"
set "TD_PWSH="
for %%P in (pwsh.exe) do if not "%%~$PATH:P"=="" set "TD_PWSH=%%~$PATH:P"
if not defined TD_PWSH if exist "%ProgramFiles%\PowerShell\7\pwsh.exe" set "TD_PWSH=%ProgramFiles%\PowerShell\7\pwsh.exe"
if defined TD_PWSH goto start

echo.
echo Touchdown setup needs PowerShell 7. It is free and comes from Microsoft.
echo To get it, run this line, then start Setup again:
echo.
echo     winget install Microsoft.PowerShell
echo.
echo Nothing was changed.
echo.
pause
exit /b 1

:start
rem Windows marks files from a download and refuses to run them. This takes the mark off the files in this folder only.
"%TD_PWSH%" -NoLogo -NoProfile -Command "Get-ChildItem -LiteralPath $env:TD_HERE -Recurse -File | Unblock-File -ErrorAction SilentlyContinue"
"%TD_PWSH%" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%TD_HERE%Start-TouchdownSetup.ps1" %*
set "TD_CODE=%ERRORLEVEL%"
if "%~1"=="" pause
exit /b %TD_CODE%
