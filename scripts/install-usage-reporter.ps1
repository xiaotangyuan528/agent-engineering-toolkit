#Requires -Version 7.2
[CmdletBinding()]
param([string]$TeamLink,[switch]$MigrateLegacy)

$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw 'The team usage plugin requires Codex desktop on Windows.' }
$market = 'agent-engineering-toolkit'
$repository = 'https://github.com/xiaotangyuan528/agent-engineering-toolkit.git'
$plugin = 'usage-reporter@agent-engineering-toolkit'
$version = '0.7.1'
$bundleSha = '2470a844012c95f41aa54cf216bcd42d1816ca841a06da140c0779fc3a17ceca'
$bound = $false
if ($PSBoundParameters.ContainsKey('TeamLink')) {
    if ($TeamLink -cnotmatch '\Ahttps://[a-z0-9-]+\.[a-z0-9-]+\.workers\.dev/join/[0-9a-f]{32}\z') { throw 'Invalid team installation link.' }
    $origin = ([uri]$TeamLink).GetLeftPart('Authority')
    $pin = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($origin))).ToLowerInvariant()
    if ($pin -cne 'bab5c075a6c488509327b1c337af52b822ebb09f3324700a3da1d28e6ed9b14c') { throw 'Unrecognized team site.' }
    $storage = Join-Path $env:LOCALAPPDATA 'TeamCodexReporterToolkit'
    $bound = (Test-Path -LiteralPath (Join-Path $storage 'device.bin') -PathType Leaf) -or
        ($MigrateLegacy -and (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'TeamCodexReporter\device.bin') -PathType Leaf))
    if ($bound) {
        Write-Output '已检测到团队绑定。仅校验和升级插件，保留原设备、待传统计和暂停状态，不申请新团队。'
    } elseif (Test-Path -LiteralPath (Join-Path $storage 'pending.json')) {
        throw 'An upload without a corresponding device was found. Review local settings before joining.'
    } else {
        Write-Output "已选择团队安装。本人审核 SessionStart 和 Stop 后，插件将自动向 $origin 提交完整的 Codex 登录邮箱和随机设备凭据摘要。"
        Write-Output '管理员批准后才上报最多 90 条官方每日 Token、近 31 天同账号本机用量、套餐、窗口使用率、采集状态和时间。可能包含接入前历史。可从 usage.cmd 暂停或撤回待审申请。'
    }
}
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

$legacyName = 'usage-reporter@team-meter'
$previousFolder = Join-Path $env:LOCALAPPDATA 'TeamCodexReporter'
$storage = Join-Path $env:LOCALAPPDATA 'TeamCodexReporterToolkit'
$registeredMarkets = @((Read-CodexPluginData -Arguments @('marketplace','list')).marketplaces)
$oldMarkets = @($registeredMarkets | Where-Object { $_.name -ceq 'team-meter' })
$oldPlugins = @()
if ($oldMarkets.Count) {
    $oldPlugins = @((Read-CodexPluginData -Arguments @('list','--marketplace','team-meter')).installed |
        Where-Object { $_.pluginId -ceq $legacyName })
}
$moveState = Test-Path -LiteralPath (Join-Path $previousFolder 'device.bin') -PathType Leaf
$retire = $moveState -or $oldPlugins.Count
if ($retire -and !$MigrateLegacy) {
    throw 'Earlier team-meter installation found. Use -MigrateLegacy only after the member requests migration. Do not clear the binding.'
}
if ($retire) {
    if ($oldPlugins.Count -gt 1 -or ($oldPlugins.Count -and !$oldPlugins[0].enabled)) {
        throw 'Review the disabled or duplicate reporter before migration.'
    }
    if (!$moveState -or (Test-Path -LiteralPath $storage)) {
        throw 'Expected one earlier enrollment and no destination folder. Both folders were left unchanged.'
    }
    $base = (Resolve-Path -LiteralPath $env:LOCALAPPDATA).ProviderPath
    $previousFolder = (Resolve-Path -LiteralPath $previousFolder).ProviderPath
    $storage = [IO.Path]::GetFullPath($storage)
    if ($previousFolder -ine (Join-Path $base 'TeamCodexReporter') -or
        $storage -ine (Join-Path $base 'TeamCodexReporterToolkit') -or
        (Get-Item -Force -LiteralPath $previousFolder).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Unexpected reporter storage location.'
    }
    $allowed = @('device.bin','state.json','pending.json','gate','paused')
    foreach ($file in Get-ChildItem -Force -LiteralPath $previousFolder) {
        if ($file.PSIsContainer -or $file.Name -notin $allowed -or
            ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Review pending changes or unexpected files in the previous enrollment folder.'
        }
    }
    if ($oldMarkets.Count) {
        $oldCatalog = Read-CodexPluginData -Arguments @('list','--marketplace','team-meter','--available')
        $other = @(@($oldCatalog.installed)+@($oldCatalog.available) | Where-Object { $_ -and $_.pluginId -ne $legacyName })
        if ($oldMarkets.Count -ne 1 -or $other.Count) { throw 'The old marketplace contains other plugins. Review it first.' }
    }
    $bound = $true
}
# Do not wait for unrelated remote marketplace catalogs to answer.
$catalog = Read-CodexPluginData -Arguments @('list','--marketplace',$market,'--available')
$installed = @($catalog.installed | Where-Object { $_.pluginId -ceq $plugin })
if ($installed.Count -gt 1 -or ($installed.Count -and (!$installed[0].enabled -or $installed[0].version -cnotin @($version,'0.4.0','0.5.0','0.5.1','0.6.0','0.7.0')))) {
    throw 'Existing plugin disabled or version differs. Ask the member before making any change.'
}
if (!$installed.Count -or $installed[0].version -cne $version) {
    $registered = @($registeredMarkets |
        Where-Object { $_.name -ceq $market })
    if (!$registered.Count) {
        $result = Read-CodexPluginData -Arguments @('marketplace','add',$repository)
        if ($result.marketplaceName -cne $market) { throw 'Unexpected marketplace name.' }
        $catalog = Read-CodexPluginData -Arguments @('list','--available','--marketplace',$market)
    }
    # Codex lists a previously installed version only under "installed".
    # Its source.path still points to the marketplace files for an upgrade.
    $found = @(@($catalog.installed) + @($catalog.available) | Where-Object { $_.pluginId -ceq $plugin })
    $sourceVersion = $null
    if ($found.Count -eq 1 -and $found[0].source.path) {
        $manifest = Join-Path $found[0].source.path '.codex-plugin\plugin.json'
        if (Test-Path -LiteralPath $manifest -PathType Leaf) {
            $sourceVersion = (Get-Content -LiteralPath $manifest -Raw -Encoding utf8 | ConvertFrom-Json).version
        }
    }
    if ($sourceVersion -cne $version) {
        $previous = @(@($catalog.installed) + @($catalog.available) |
            Where-Object { $_.marketplaceName -ceq $market } | Select-Object -First 1)
        $origin = $previous[0].marketplaceSource
        if ($origin.sourceType -ne 'git' -or $origin.source -notin @($repository,$repository.Substring(0,$repository.Length-4),'xiaotangyuan528/agent-engineering-toolkit')) {
            throw 'The registered marketplace is local or from another source. Review it first. No source was replaced.'
        }
        $null = Read-CodexPluginData -Arguments @('marketplace','upgrade',$market)
        $catalog = Read-CodexPluginData -Arguments @('list','--available','--marketplace',$market)
        $found = @(@($catalog.installed) + @($catalog.available) | Where-Object { $_.pluginId -ceq $plugin })
    }
    if ($found.Count -ne 1) {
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
if ($retire) {
    # Install and verify the successor before retiring the old plugin. The new
    # hook refuses to run while the earlier device.bin is present. Do not run
    # the old uninstaller, which also clears the local enrollment.
    $gate = [IO.File]::Open((Join-Path $previousFolder 'gate'),'OpenOrCreate','ReadWrite','None')
    try {
        if ((Test-Path -LiteralPath $storage) -or !(Test-Path -LiteralPath (Join-Path $previousFolder 'device.bin'))) {
            throw 'Enrollment changed during setup. No storage was replaced.'
        }
        if ($oldPlugins.Count) {
            $null = Read-CodexPluginData -Arguments @('remove',$legacyName)
            $left = @((Read-CodexPluginData -Arguments @('list','--marketplace','team-meter')).installed |
                Where-Object { $_.pluginId -ceq $legacyName })
            if ($left.Count) { throw 'Could not retire the previous reporter. Storage was left intact.' }
        }
        if ($oldMarkets.Count) {
            $null = Read-CodexPluginData -Arguments @('marketplace','remove','team-meter')
        }
    } finally { $gate.Dispose() }
    # Same Windows user, same parent directory. No credential is decrypted or
    # exported. Directory.Move refuses an existing destination.
    [IO.Directory]::Move($previousFolder,$storage)
    if (!(Test-Path -LiteralPath (Join-Path $storage 'device.bin') -PathType Leaf)) {
        throw 'Check migrated enrollment before enabling the hooks.'
    }
    Write-Output '已迁移原设备绑定、上报状态和暂停设置。无需再次申请。请审核新插件的两项 Hook。'
}
Write-Output "Installed and verified $plugin $version"
if ($TeamLink -and !$bound) {
    & (Join-Path $cache 'report.ps1') -Mode prepare -TeamLink $TeamLink
    Write-Output '团队接入已配置。安装器未读取账号或发送申请。本人审核两项 Hook 后，在下次会话事件自动申请。'
    if (Test-Path -LiteralPath (Join-Path $storage 'paused')) { Write-Output '先前已暂停。本人在 usage.cmd 中选择恢复后才会申请。' }
} else {
    Write-Output 'No account data was read or sent by this installer. No team settings were added.'
}
Write-Output "Optional local controls: $(Join-Path $cache 'usage.cmd')"
Write-Output 'In Codex Settings > Hooks, review SessionStart and Stop yourself. Start a new chat after both approvals.'
