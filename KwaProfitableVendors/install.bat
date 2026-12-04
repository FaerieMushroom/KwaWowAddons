@echo off
setlocal
set "SCRIPT_DIR=%~dp0"
set "DEST_DIR=C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\KwaProfitableVendors"

if not exist "%DEST_DIR%" mkdir "%DEST_DIR%"

copy /Y "%SCRIPT_DIR%KwaProfitableVendors.toc" "%DEST_DIR%\" >nul
copy /Y "%SCRIPT_DIR%KwaProfitableVendors.lua" "%DEST_DIR%\" >nul

echo Installed to %DEST_DIR%
endlocal
