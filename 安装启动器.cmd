@echo off
chcp 65001 >nul
set "INSTALLER=%~dp0Install-CodexLaunchers.ps1"

if not exist "%INSTALLER%" (
    echo ERROR: Install-CodexLaunchers.ps1 was not found.
    echo Keep all package files in the same directory.
    pause
    exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%INSTALLER%"
set "RESULT=%ERRORLEVEL%"

if not "%RESULT%"=="0" (
    echo.
    echo Installation failed with exit code %RESULT%.
    pause
)

exit /b %RESULT%
