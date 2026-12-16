#Requires -Version 7.2
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw 'The team usage plugin requires Codex desktop on Windows.' }
$market = 'agent-engineering-toolkit'
$repository = 'https://github.com/xiaotangyuan528/agent-engineering-toolkit.git'
$plugin = 'usage-reporter@agent-engineering-toolkit'
$version = '0.4.0'
$bundleSha = 'c00e2f379e3bc2ad17e2c092bc968a9a73585c8728221ce3078a8802288c2169'
$codex = (Get-Command codex.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
if (!$codex) {
    $package = Get-AppxPackage -Name OpenAI.Codex | Select-Object -First 1
    if (!$package) { throw 'Open the Windows Codex desktop app first.' }
    $codex = Join-Path $package.InstallLocation 'app\resources\codex.exe'
}
$homeDir = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME '.codex' }

function Read-CodexPluginData([string[]]$Arguments) {
    $text = & $codex plugin @Arguments --json
    if ($LASTEXITCODE) { throw 'Codex plugin command failed. Check the registered marketplace and Codex version.' }
    return ($text | ConvertFrom-Json)
}

function Test-ReporterBundle([string]$Root) {
    $expected = @('.codex-plugin/plugin.json','collect.ps1','hooks/hooks.json','local.mjs','menu.ps1','report.ps1','run.cmd','usage.cmd')
    $folder = Get-Item -LiteralPath $Root -Force
    if (!$folder.PSIsContainer -or ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Invalid plugin root.' }
    $entries = @(Get-ChildItem -Force -LiteralPath $Root -Recurse)
    if (@($entries | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }).Count -or
        @($entries | Where-Object { !$_.PSIsContainer }).Count -ne $expected.Count) {
        throw 'Unexpected files or links. Review the installed plugin before continuing.'
    }
    $lines = foreach ($name in $expected) {
        $digest = (Get-FileHash -LiteralPath (Join-Path $Root $name) -Algorithm SHA256).Hash.ToLowerInvariant()
        "$name $digest"
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($lines -join [char]10))
    if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() -cne $bundleSha) {
        throw 'Plugin version or checksum mismatch. Review the current release. No invitation was configured.'
    }
}

$catalog = Read-CodexPluginData -Arguments @('list','--available')
if (@($catalog.installed | Where-Object { $_.name -eq 'usage-reporter' -and $_.pluginId -ne $plugin }).Count -or
    (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'TeamCodexReporter\device.bin'))) {
    throw 'Legacy reporter detected. Keep the existing enrollment. Do not run two reporters.'
}
$installed = @($catalog.installed | Where-Object { $_.pluginId -ceq $plugin })
if ($installed.Count -gt 1 -or ($installed.Count -and (!$installed[0].enabled -or $installed[0].version -cne $version))) {
    throw 'Existing plugin disabled or version differs. Ask the member before making any change.'
}
if (!$installed.Count) {
    $registered = @((Read-CodexPluginData -Arguments @('marketplace','list')).marketplaces |
        Where-Object { $_.name -ceq $market })
    if (!$registered.Count) {
        $result = Read-CodexPluginData -Arguments @('marketplace','add',$repository)
        if ($result.marketplaceName -cne $market) { throw 'Unexpected marketplace name.' }
        $catalog = Read-CodexPluginData -Arguments @('list','--available','--marketplace',$market)
    }
    $found = @($catalog.available | Where-Object { $_.pluginId -ceq $plugin })
    if (!$found.Count) {
        $previous = @(@($catalog.installed) + @($catalog.available) |
            Where-Object { $_.marketplaceName -ceq $market } | Select-Object -First 1)
        $origin = $previous[0].marketplaceSource
        if ($origin.sourceType -ne 'git' -or $origin.source -notin @($repository,$repository.Substring(0,$repository.Length-4),'xiaotangyuan528/agent-engineering-toolkit')) {
            throw 'The registered marketplace is local or from another source. Review it first. No source was replaced.'
        }
        $null = Read-CodexPluginData -Arguments @('marketplace','upgrade',$market)
        $catalog = Read-CodexPluginData -Arguments @('list','--available','--marketplace',$market)
        $found = @($catalog.available | Where-Object { $_.pluginId -ceq $plugin })
    }
    if ($found.Count -ne 1 -or $found[0].version -cne $version) {
        throw 'Register the official agent-engineering-toolkit marketplace or refresh its Git snapshot first.'
    }
    Test-ReporterBundle $found[0].source.path
    $installedResult = Read-CodexPluginData -Arguments @('add',$plugin)
    if ($installedResult.pluginId -cne $plugin -or $installedResult.version -cne $version) { throw 'Install result mismatch.' }
}
$after = Read-CodexPluginData -Arguments @('list','--marketplace',$market)
$ready = @($after.installed | Where-Object { $_.pluginId -ceq $plugin -and $_.enabled -and $_.version -ceq $version })
if ($ready.Count -ne 1) { throw 'Codex has not enabled the expected plugin.' }
$cache = Join-Path $homeDir "plugins\cache\$market\usage-reporter\$version"
Test-ReporterBundle $cache
Write-Output "Installed and verified $plugin $version"
Write-Output 'No account data was read or sent by this installer. Reporting to a team requires separate local enrollment.'
Write-Output "Optional local controls: $(Join-Path $cache 'usage.cmd')"
Write-Output 'In Codex Settings > Hooks, review SessionStart and Stop yourself. Start a new chat after both approvals.'
