@echo off
rem Photo Importer - double-click to start it.
rem Each time, this makes (or refreshes) the Photo Importer shortcut in this folder and in the Start menu,
rem then starts Photo Importer from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start Photo Importer without a console window.
rem The execution-policy bypass applies to Photo Importer's own run only; no Windows settings are changed.
rem If Photo Importer doesn't open, run   "Photo Importer.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Photo-Importer.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-PhotoImporterShortcut.ps1" -Launch
if errorlevel 1 pause
