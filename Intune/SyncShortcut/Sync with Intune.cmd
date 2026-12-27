@echo off
title Sync with Intune
echo.
echo   Asking Intune for the latest apps and settings...
schtasks /run /tn "\Intune Sync Now" >nul 2>&1
if errorlevel 1 (
    echo.
    echo   The sync could not start. Please contact IT.
    timeout /t 15 >nul
    exit /b 1
)
reg query "HKLM\SOFTWARE\Classes\intunemanagementextension" >nul 2>&1 && start "" "intunemanagementextension://syncapp"
echo.
echo   Sync started. New apps and settings can take a few minutes to show up.
echo   You can close this window.
timeout /t 8 >nul
