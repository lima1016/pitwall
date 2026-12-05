@echo off
rem pitwall installer for Windows PCs where security software blocks "irm ... | iex".
rem
rem   curl.exe -fsSLo install.cmd https://raw.githubusercontent.com/lima1016/pitwall/main/install.cmd && install.cmd && del install.cmd
rem
rem Downloads install.ps1 to a file and runs it. The install itself is install.ps1 (same checks,
rem same options: PITWALL_VERSION, PITWALL_INSTALL_DIR, ...).
setlocal
set "PITWALL_PS1=%TEMP%\pitwall-install-%RANDOM%%RANDOM%.ps1"
curl.exe -fsSL -o "%PITWALL_PS1%" https://raw.githubusercontent.com/lima1016/pitwall/main/install.ps1
if errorlevel 1 (
  echo pitwall: could not download install.ps1
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%PITWALL_PS1%"
set "PITWALL_RC=%ERRORLEVEL%"
del "%PITWALL_PS1%" >nul 2>&1
exit /b %PITWALL_RC%
