#Requires -Version 7.2
# Invoked by the current registered Codex runtime under this user's normal policy.
$ErrorActionPreference='Stop'
$homeDir=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..\..'))
if((Join-Path $homeDir 'plugins\cache\agent-engineering-toolkit\usage-reporter\0.10.3') -ine $PSScriptRoot){
    throw 'Unexpected installation path'
}
$env:CODEX_HOME=$homeDir
& (Join-Path $PSScriptRoot 'report.ps1') -Mode run -Scheduled
