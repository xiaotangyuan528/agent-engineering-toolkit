@echo off
setlocal
set "REPORT_FILE=%~dp0report.ps1"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "$p = Get-AppxPackage 'OpenAI.CodexPrimaryRuntime*' | Sort-Object Version -Descending | ForEach-Object { Join-Path $_.InstallLocation 'dependencies\native\powershell\pwsh.exe' } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1; if (!$p) {exit 1}; & $p -NoProfile -NonInteractive -File $env:REPORT_FILE; exit $LASTEXITCODE"
