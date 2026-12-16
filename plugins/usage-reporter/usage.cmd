@echo off
setlocal
set "PANEL_FILE=%~dp0menu.ps1"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -Command "$p = Get-AppxPackage 'OpenAI.CodexPrimaryRuntime*' | Sort-Object Version -Descending | ForEach-Object { Join-Path $_.InstallLocation 'dependencies\native\powershell\pwsh.exe' } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1; if (!$p) { $p='pwsh.exe' }; & $p -NoProfile -File $env:PANEL_FILE; exit $LASTEXITCODE"
if errorlevel 1 pause
