#Requires -Version 7.2
[CmdletBinding()]
param([string]$TeamLink)

$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw 'The team usage plugin requires Codex desktop on Windows.' }
$market = 'agent-engineering-toolkit'
$repository = 'https://github.com/xiaotangyuan528/agent-engineering-toolkit.git'
$plugin = 'usage-reporter@agent-engineering-toolkit'
$version = '0.6.0'
$bundleSha = '9ec108a39a0760cdb0725a59edccabd411715b7ad750305eb6d80f192614f7b5'
$bound = $false
if ($PSBoundParameters.ContainsKey('TeamLink')) {
    if ($TeamLink -cnotmatch '\Ahttps://[a-z0-9-]+\.[a-z0-9-]+\.workers\.dev/join/[0-9a-f]{32}\z') { throw 'Invalid team installation link.' }
    $origin = ([uri]$TeamLink).GetLeftPart('Authority')
    $pin = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($origin))).ToLowerInvariant()
    if ($pin -cne 'bab5c075a6c488509327b1c337af52b822ebb09f3324700a3da1d28e6ed9b14c') { throw 'Unrecognized team site.' }
    $storage = Join-Path $env:LOCALAPPDATA 'TeamCodexReporterToolkit'
    $bound = Test-Path -LiteralPath (Join-Path $storage 'device.bin')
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

$catalog = Read-CodexPluginData -Arguments @('list','--available')
if (@($catalog.installed | Where-Object { $_.name -eq 'usage-reporter' -and $_.pluginId -ne $plugin }).Count -or
    (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'TeamCodexReporter\device.bin'))) {
    throw 'Legacy reporter detected. Keep the existing enrollment. Do not run two reporters.'
}
$installed = @($catalog.installed | Where-Object { $_.pluginId -ceq $plugin })
if ($installed.Count -gt 1 -or ($installed.Count -and (!$installed[0].enabled -or $installed[0].version -cnotin @($version,'0.4.0','0.5.0','0.5.1')))) {
    throw 'Existing plugin disabled or version differs. Ask the member before making any change.'
}
if (!$installed.Count -or $installed[0].version -cne $version) {
    $registered = @((Read-CodexPluginData -Arguments @('marketplace','list')).marketplaces |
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
