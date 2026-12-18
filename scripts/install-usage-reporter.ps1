#Requires -Version 7.2
[CmdletBinding()]
param([string]$TeamLink,[switch]$MigrateLegacy,[switch]$InstallOnly,[switch]$Uninstall,[switch]$KeepSchedule,[switch]$PreviousCatalog)

$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw 'The team usage plugin requires Codex desktop on Windows.' }
$market = 'agent-engineering-toolkit'
$plugin = 'usage-reporter@agent-engineering-toolkit'
$version = '0.10.4'
$bundleSha = 'cf1e2d200fc028e868155654da584eb3549c5075254091f689ae840eccf9b812'
if ($KeepSchedule -and ($Uninstall -or $InstallOnly -or $MigrateLegacy -or $PSBoundParameters.ContainsKey('TeamLink'))) { throw 'Use -KeepSchedule alone for an existing installation.' }
if ($Uninstall -and ($InstallOnly -or $MigrateLegacy -or $PSBoundParameters.ContainsKey('TeamLink'))) { throw 'Run -Uninstall separately.' }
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
        Write-Output '已检测到团队绑定。保留原设备、待传统计和暂停状态，不申请新团队。'
    } elseif ((Test-Path -LiteralPath (Join-Path $storage 'pending.json')) -or
        (Test-Path -LiteralPath (Join-Path $storage 'enroll.bin')) -or
        (Test-Path -LiteralPath (Join-Path $storage 'outbox-v1.sqlite'))) {
        throw 'An upload without a corresponding device was found. Review local settings before joining.'
    } else {
        Write-Output "已选择团队安装。安装后启用 Windows 每日统计，首次申请会向 $origin 提交完整的 Codex 登录邮箱和随机设备凭据摘要。"
        Write-Output '管理员批准后才上报最多 90 条官方每日 Token、近 31 天同账号本机用量、套餐、窗口使用率、采集状态和时间。可能包含接入前历史。可从 usage.cmd 暂停或撤回待审申请。默认按 OpenAI、Custom、其他和未知来源分类补算，usage.cmd 选 9 可关闭。'
    }
}
if (!$Uninstall -and ($TeamLink -or (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'TeamCodexReporterToolkit\device.bin')))) {
    if (!$InstallOnly) { Write-Output '团队安装将为当前 Windows 用户启用可见的每日计划任务，使用普通权限，日常上报和登录补跑均无弹窗，关机时不唤醒电脑。可随时用 usage.cmd 选 3 暂停并移除任务。' }
    Write-Output '首次绑定或升级到新版本后立即尝试上报。当天已查过官方用量时只补报已授权的本机数据。平时按北京时间每天 09:00 至 16:00 错峰采一次。电脑错过时，登录或唤醒后可补跑。断网补发沿用原记录。'
    Write-Output '本团队默认按日上报近 31 天的 OpenAI、Custom、其他和未知来源分类、计数依据、记录条数、输入、输出及缓存。换绑后续用上一账号的旧对话，按换绑时间暂估，切回旧账号可能多算。'
    Write-Output '不上传对话、代码、路径、服务网址或 Codex 凭证。已关闭分类或暂停的设置会保留。可在 usage.cmd 选 9 关闭分类，选 3 暂停全部上报。'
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
    $expected = @('.codex-plugin/plugin.json','background.js','cadence.ps1','collect.ps1','delivery.ps1','dispatch.ps1','local.mjs','menu.ps1','outbox.mjs','report.ps1','schedule.ps1','usage.cmd')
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

function Test-ReporterLauncher([string]$Root) {
    # Run only the verified startup probe before touching the previous installation.
    foreach ($base in 'HKCU:', 'HKLM:') {
        $key = "$base\SOFTWARE\Microsoft\Windows Script Host\Settings"
        $policy = Get-ItemProperty -LiteralPath $key -Name Enabled -ErrorAction SilentlyContinue
        if ($null -ne $policy.Enabled -and $policy.Enabled -eq 0) { throw 'Windows Script Host 已停用，未替换原安装和定时任务。' }
    }
    $hostPath = Join-Path $env:SystemRoot 'System32\wscript.exe'
    $launcher = Join-Path $Root 'background.js'
    $probe = Start-Process -FilePath $hostPath -ArgumentList ('//B //NoLogo //E:JScript "' + $launcher + '" --check') -WindowStyle Hidden -PassThru
    try {
        if (!$probe.WaitForExit(30000) -or $probe.ExitCode -ne 23) {
            throw '无窗口启动检查失败。请检查 Windows 脚本策略与 Codex 运行时，未替换原安装和定时任务。'
        }
    } finally { $probe.Dispose() }
}
function Test-MeterRuntime {
    $runtime = Get-AppxPackage 'OpenAI.CodexPrimaryRuntime*' | Sort-Object Version -Descending |
        Where-Object { Test-Path -LiteralPath (Join-Path $_.InstallLocation 'dependencies\native\powershell\pwsh.exe') } | Select-Object -First 1
    if (!$runtime) { throw 'Update or reopen Codex desktop before installing. No runtime was downloaded.' }
    $node = Join-Path $runtime.InstallLocation 'dependencies\node\bin\node.exe'
    $check = @'
import {DatabaseSync,backup} from 'node:sqlite'
import {createZstdDecompress,gzipSync,gunzipSync} from 'node:zlib'
if(+process.versions.node.split('.')[0]<24||typeof backup!=='function'||typeof createZstdDecompress!=='function'||gunzipSync(gzipSync('ok')).toString()!=='ok')process.exit(1)
const db=new DatabaseSync(':memory:')
db.exec('BEGIN IMMEDIATE; CREATE TABLE probe(ok INTEGER); ROLLBACK')
db.close()
'@
    if (!(Test-Path -LiteralPath $node -PathType Leaf)) { throw 'The Codex runtime is missing Node.js.' }
    $check | & $node --input-type=module - 2>$null
    if ($LASTEXITCODE) { throw 'Codex desktop needs Node 24, SQLite and compression support. Existing data was left in place.' }
    return $node
}
# Keep existing installations on their registered marketplace. A new install
# uses the organization unless the pinned team guide used the pre-transfer URL.
function Get-ReporterRepository([switch]$Previous) {
    if ($Previous) { return 'xiaotangyuan528/agent-engineering-toolkit' }
    return 'zhisuan-sanbu/agent-engineering-toolkit'
}
function Test-ReporterGitSource($Origin) {
    if ($Origin.sourceType -cne 'git' -or $Origin.source -isnot [string]) { return $false }
    foreach ($slug in @((Get-ReporterRepository), (Get-ReporterRepository -Previous))) {
        if ($Origin.source -cin @($slug, "https://github.com/$slug", "https://github.com/$slug.git")) { return $true }
    }
    return $false
}
function Assert-MeterSource($Info) {
    $origin = $Info.marketplaceSource
    if (Test-ReporterGitSource $origin) { return }
    if ($origin.sourceType -ceq 'local' -and $origin.source -and $Info.source.path) {
        # A local catalog is accepted only at the declared path, with all bytes pinned.
        $root = [IO.Path]::GetFullPath($origin.source).Replace('\\?\','')
        $actual = [IO.Path]::GetFullPath($Info.source.path).Replace('\\?\','')
        if ($actual -ieq (Join-Path $root 'plugins\usage-reporter')) { return }
    }
    throw 'Unexpected marketplace source. No repository was replaced.'
}
function Write-UpgradeFile([string]$Path,[byte[]]$Data) {
    $file = [IO.File]::Open("$Path.tmp",'Create','Write','None')
    try { $file.Write($Data,0,$Data.Length); $file.Flush($true) } finally { $file.Dispose() }
    [IO.File]::Move("$Path.tmp",$Path,$true)
}
function Write-UpgradeStep([string]$Step) {
    $progressRecord.stage = $Step
    $bytes = [Text.Encoding]::UTF8.GetBytes(($progressRecord | ConvertTo-Json -Compress))
    Write-UpgradeFile (Join-Path $recovery 'upgrade.json') $bytes
}
function Save-MeterRecovery([string]$Source,[string]$OldVersion) {
    # All writers, including the legacy hook, share the caller's gate.
    $items = @(Get-ChildItem -LiteralPath $Source -File -Force | Where-Object {
        $_.Name -cmatch '^(?:device\.bin|cadence\.bin|consent\.bin|state\.json|pending\.json|paused|team\.bin|enroll\.bin|(?:staging|sources)-[a-f0-9]{32}\.bin)(?:\.tmp)?$'
    })
    $queue = Join-Path $Source 'outbox-v1.sqlite'
    $hasDb = Test-Path -LiteralPath $queue -PathType Leaf
    if (!$items.Count -and !$hasDb) { return }
    [void][IO.Directory]::CreateDirectory($recovery)
    Assert-MeterDirectory $recovery
    $size = (Get-ChildItem -LiteralPath $Source -File -Force | Measure-Object Length -Sum).Sum
    $disk = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($Source))
    if ($disk.AvailableFreeSpace -lt (4MB + 4 * $size)) { throw 'Not enough space for a verified upgrade backup.' }
    $inventory = [ordered]@{}
    foreach ($item in $items) {
        $inventory[$item.Name] = [Convert]::ToBase64String([IO.File]::ReadAllBytes($item.FullName))
    }
    if ($hasDb) {
        # SQLite online backup includes committed WAL pages. Never copy a live main file alone.
        $scratch = Join-Path $recovery ('snapshot-'+[guid]::NewGuid().ToString('N')+'.sqlite')
        $backup = @'
import {DatabaseSync,backup} from 'node:sqlite'
const [, ,source,out]=process.argv
const live=new DatabaseSync(source,{readOnly:true})
if(![1,2].includes(live.prepare('PRAGMA user_version').get().user_version))throw Error('Unknown data version')
try{await backup(live,out)}finally{live.close()}
const copy=new DatabaseSync(out)
try{
 copy.exec('PRAGMA journal_mode=DELETE')
 if(copy.prepare('PRAGMA quick_check').get().quick_check!=='ok')throw Error('Backup check failed')
}finally{copy.close()}
'@
        try {
            $backup | & $node --input-type=module - $queue $scratch 2>$null
            if ($LASTEXITCODE) { throw 'Newer or damaged outbox. Existing storage and plugin left in place.' }
            $inventory['outbox-v1.sqlite'] = [Convert]::ToBase64String([IO.File]::ReadAllBytes($scratch))
        } finally {
            foreach ($suffix in @('','-shm','-wal','-journal')) { [IO.File]::Delete($scratch+$suffix) }
        }
    }
    $plain = [Text.Encoding]::UTF8.GetBytes(($inventory | ConvertTo-Json -Compress))
    $scope = [Security.Cryptography.DataProtectionScope]::CurrentUser
    $sealed = [Security.Cryptography.ProtectedData]::Protect($plain,$null,$scope)
    $name = "before-$version.dpapi"
    $target = Join-Path $recovery $name
    Write-UpgradeFile $target $sealed
    $read = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($target),$null,$scope)
    if (![Security.Cryptography.CryptographicOperations]::FixedTimeEquals($read,$plain)) { throw 'Upgrade backup verification failed.' }
    $script:progressRecord = @{version=$version;from=$OldVersion;backup=$name;sha256=(Get-FileHash -LiteralPath $target).Hash}
    Write-UpgradeStep 'backed-up'
}
function Assert-MeterDirectory([string]$Path) {
    if ((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint -or
        @(Get-ChildItem -LiteralPath $Path -Force -Attributes ReparsePoint).Count) { throw 'Check the reporter directory for unexpected links.' }
}

# Uninstalling the application and revoking its schedule are independent of
# forgetting a member. Do not delete a key, pending request, queue or day marker.
function Test-ReporterAction($action,[string]$parent){
    # Accept only our current launcher or the exact pre-0.10.4 resolver.
    $version='\d{1,4}\.\d{1,4}\.\d{1,4}'
    if($action.Execute -ieq (Join-Path $env:SystemRoot 'System32\wscript.exe')){
        $pattern='\A//B //NoLogo //E:JScript "'+[regex]::Escape($parent)+$version+'\\background\.js"\z'
        return $action.Arguments -cmatch $pattern
    }
    if($action.Execute -ine (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')){return $false}
    $entry=[regex]::Escape($parent.Replace("'","''"))+$version+'\\dispatch\.ps1'
    $legacy=@'
-NoProfile -NonInteractive -Command "$p=Get-AppxPackage 'OpenAI.CodexPrimaryRuntime*' | Sort-Object Version -Descending | ForEach-Object { Join-Path $_.InstallLocation 'dependencies\native\powershell\pwsh.exe' } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1; if(!$p){exit 2}; & $p -NoProfile -NonInteractive -File 'ENTRYPOINT'; exit $LASTEXITCODE"
'@
    return ($action.Arguments -creplace $entry,'ENTRYPOINT') -ceq $legacy -and $action.Arguments -cmatch $entry
}
function Get-ReporterSchedule {
    $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($sid))).ToLowerInvariant()
    $name = 'Codex Team Usage - '+$hash.Substring(0,12)
    $description = 'Codex Team Usage | usage-reporter@agent-engineering-toolkit | '+$sid
    $tasks = @(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object { $_.TaskName -ieq $name })
    if ($tasks.Count) {
        $task = $tasks[0]
        $owner = [string]$task.Principal.UserId
        if ($owner -and $owner -notmatch '^S-1-') {
            $owner = [Security.Principal.NTAccount]::new($owner).Translate([Security.Principal.SecurityIdentifier]).Value
        }
        $prefix = Join-Path ([IO.Path]::GetFullPath($homeDir)) 'plugins\cache\agent-engineering-toolkit\usage-reporter\'
        if ($tasks.Count -ne 1 -or $owner -cne $sid -or $task.Description -cne $description -or
            [string]$task.Principal.LogonType -ne 'Interactive' -or [string]$task.Principal.RunLevel -ne 'Limited' -or
            $task.Actions.Count -ne 1 -or !(Test-ReporterAction $task.Actions[0] $prefix)) {
            throw '同名任务的用户、说明或路径与本插件不符，已停止。未移除其他计划任务。'
        }
    }
    return $tasks
}
function Remove-ReporterSchedule {
    $tasks = @(Get-ReporterSchedule)
    $task = $tasks[0]
    $name = $task.TaskName
    foreach ($file in 'consent.bin','consent.bin.tmp') {
        $path = Join-Path $storage $file
        if (Test-Path -LiteralPath $path -PathType Leaf) { [IO.File]::Delete($path) }
    }
    if ($tasks.Count) {
        Unregister-ScheduledTask -InputObject $task -Confirm:$false -ErrorAction Stop
        if (@(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object { $_.TaskName -ieq $name }).Count) {
            throw '计划任务未能移除，请保留原绑定并重试。'
        }
        Write-Output '已移除本用户的 Codex Team Usage 定时任务。'
    } else { Write-Output '未发现本插件的 Windows 定时任务。' }
}
function Remove-ReporterPackage {
    $null = Read-CodexPluginData -Arguments @('remove',$plugin)
    $left = @((Read-CodexPluginData -Arguments @('list','--marketplace',$market)).installed |
        Where-Object { $_.pluginId -ceq $plugin })
    if ($left.Count) { throw '统计插件未完全移除，请稍后重试。' }
}
function Remove-ReporterInstallation {
    $current = @()
    if (@($registeredMarkets | Where-Object { $_.name -ceq $market }).Count) {
        $current = @((Read-CodexPluginData -Arguments @('list','--marketplace',$market)).installed |
            Where-Object { $_.pluginId -ceq $plugin })
    }
    if ($current.Count -gt 1) { throw 'Multiple installations found. Check the plugin list.' }
    if ($current.Count) { Assert-MeterSource $current[0] }
    $guard = $null
    try {
        if (Test-Path -LiteralPath $storage) {
            Assert-MeterDirectory $storage
            try { $guard = [IO.File]::Open((Join-Path $storage 'gate'),'OpenOrCreate','ReadWrite','None') }
            catch { throw '统计正在运行。请稍后再卸载。' }
        }
        Remove-ReporterSchedule
        if ($current.Count) { Remove-ReporterPackage }
        Write-Output '统计插件已卸载。保留原绑定、待传数据、暂停设置和当天采集记录，未移除其他插件。'
    } finally {
        if ($guard) { $guard.Dispose() }
    }
}

$legacyName = 'usage-reporter@team-meter'
$previousFolder = Join-Path $env:LOCALAPPDATA 'TeamCodexReporter'
$storage = Join-Path $env:LOCALAPPDATA 'TeamCodexReporterToolkit'
$recovery = Join-Path $env:LOCALAPPDATA 'TeamCodexReporterToolkit-Recovery'
$dataGate = $null
$progressRecord = $null
$mutexPath = Join-Path $env:LOCALAPPDATA '.TeamCodexReporterToolkit-upgrade.lock'
try {
    $upgradeLock = [IO.FileStream]::new($mutexPath,'OpenOrCreate','ReadWrite','None',4096,'DeleteOnClose')
} catch { throw 'Another setup is active or the local profile is read-only. Try again later.' }
try {
$registeredMarkets = @((Read-CodexPluginData -Arguments @('marketplace','list')).marketplaces)
if ($Uninstall) {
    Remove-ReporterInstallation
    return
}
$node = Test-MeterRuntime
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
$catalog = if (@($registeredMarkets | Where-Object { $_.name -ceq $market }).Count) {
    Read-CodexPluginData -Arguments @('list','--marketplace',$market,'--available')
} else { @{installed=@();available=@()} }
$installed = @($catalog.installed | Where-Object { $_.pluginId -ceq $plugin })
if ($installed.Count -gt 1 -or ($installed.Count -and !$installed[0].enabled)) {
    throw '已停用或存在多份统计插件。安装器不会擅自启用，请先检查插件列表。'
}
if ($installed.Count) {
    Assert-MeterSource $installed[0]
    $previousVersion = [string]$installed[0].version
    if ($previousVersion -cnotmatch '^\d{1,4}\.\d{1,4}\.\d{1,4}$' -or [version]$previousVersion -gt [version]$version) {
        throw '无法识别现有版本或已安装更新版本，不执行降级。'
    }
}
$changing = !$installed.Count -or $previousVersion -cne $version
if ($KeepSchedule) {
    $existingTask = Get-ReporterSchedule
    if (!$installed.Count -or !$existingTask.Settings.Enabled -or $existingTask.Triggers.Count -ne 2 -or
        (Test-Path -LiteralPath "$storage\paused") -or !(Test-Path -LiteralPath "$storage\consent.bin") -or
        !(Test-Path -LiteralPath "$storage\device.bin") -or !(Test-Path -LiteralPath "$storage\cadence.bin")) {
        throw 'A running team installation with a matching task is required. Nothing was changed.'
    }
}
$sourceFolder = if ($retire) { $previousFolder } else { $storage }
if (Test-Path -LiteralPath $sourceFolder) {
    Assert-MeterDirectory $sourceFolder
    if ($changing -or $retire) {
        try { $dataGate = [IO.File]::Open((Join-Path $sourceFolder 'gate'),'OpenOrCreate','ReadWrite','None') }
        catch { throw 'A usage collection is running. Keep the current installation and retry shortly.' }
    }
}
if ($changing) {
    $registered = @($registeredMarkets |
        Where-Object { $_.name -ceq $market })
    if (!$registered.Count) {
        $repository = 'https://github.com/{0}.git' -f (Get-ReporterRepository -Previous:$PreviousCatalog)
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
        if (!(Test-ReporterGitSource $origin)) {
            throw 'The registered marketplace is local or from another source. Review it first. No source was replaced.'
        }
        $null = Read-CodexPluginData -Arguments @('marketplace','upgrade',$market)
        $catalog = Read-CodexPluginData -Arguments @('list','--available','--marketplace',$market)
        $found = @(@($catalog.installed) + @($catalog.available) | Where-Object { $_.pluginId -ceq $plugin })
    }
    if ($found.Count -ne 1) {
        throw 'Register the official agent-engineering-toolkit marketplace or refresh its Git snapshot first.'
    }
    Assert-MeterSource $found[0]
    Test-ReporterBundle $found[0].source.path
    if (!$InstallOnly -and ($TeamLink -or $bound -or (Test-Path -LiteralPath "$storage\device.bin")) -and
        !(Test-Path -LiteralPath "$sourceFolder\paused")) {
        Test-ReporterLauncher $found[0].source.path
    }
    if ($dataGate) {
        $from = if ($retire) { 'team-meter' } elseif ($installed.Count) { $previousVersion } else { 'existing-storage' }
        Save-MeterRecovery $sourceFolder $from
    }
    # Validate the new source and back up state before taking the old package
    # offline. The same exclusive gate covers cleanup, removal and reinstallation.
    if (!$KeepSchedule -and ($installed.Count -or $dataGate)) { Remove-ReporterSchedule }
    if ($installed.Count) {
        Remove-ReporterPackage
        Write-Output '原统计插件已卸载。保留原绑定、暂停设置与待传记录。'
    }
    $installedResult = Read-CodexPluginData -Arguments @('add',$plugin)
    if ($installedResult.pluginId -cne $plugin -or $installedResult.version -cne $version) { throw 'Install result mismatch.' }
}
$after = Read-CodexPluginData -Arguments @('list','--marketplace',$market)
$ready = @($after.installed | Where-Object { $_.pluginId -ceq $plugin -and $_.enabled -and $_.version -ceq $version })
if ($ready.Count -ne 1 -or @($after.installed | Where-Object pluginId -CEQ $plugin).Count -ne 1) { throw 'Codex has not enabled the expected plugin.' }
$cache = Join-Path $homeDir "plugins\cache\$market\usage-reporter\$version"
Test-ReporterBundle $cache
if ($retire) {
    # Install and verify the successor before retiring the old plugin. The new
    # reporter refuses to run while the earlier device.bin is present. Do not run
    # the old uninstaller, which also clears the local enrollment.
    if (!$progressRecord) { Save-MeterRecovery $sourceFolder 'team-meter' }
    if ($progressRecord) { Write-UpgradeStep 'migrating' }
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
    } finally { $dataGate.Dispose(); $dataGate = $null }
    # Same Windows user, same parent directory. No credential is decrypted or
    # exported. Directory.Move refuses an existing destination.
    [IO.Directory]::Move($previousFolder,$storage)
    if (!(Test-Path -LiteralPath (Join-Path $storage 'device.bin') -PathType Leaf)) {
        throw 'Check migrated enrollment before enabling daily reporting.'
    }
    Write-Output '已迁移原设备绑定、上报状态和暂停设置。无需再次申请。'
}
if ($progressRecord) { Write-UpgradeStep 'verified' }
if ($dataGate) { $dataGate.Dispose(); $dataGate = $null }
Write-Output "Installed and verified $plugin $version"
if ($TeamLink -and !$bound) {
    & (Join-Path $cache 'report.ps1') -Mode prepare -TeamLink $TeamLink
    Write-Output '团队接入已配置。启用后自动提交申请。'
    if (Test-Path -LiteralPath (Join-Path $storage 'paused')) { Write-Output '先前已暂停。本人在 usage.cmd 中选择恢复后才会申请。' }
} else {
    Write-Output 'No account data was read or sent by this installer. No team settings were added.'
}
if (Test-Path -LiteralPath (Join-Path $storage 'device.bin')) {
    Write-Output '已保留原绑定。本团队默认补算全来源，无需重新申请。仍使用原来的团队和既有设置。'
}
Write-Output "Optional local controls: $(Join-Path $cache 'usage.cmd')"
if ($InstallOnly) {
    Write-Output '仅完成安装校验，未启动任何新任务。'
} elseif (Test-Path -LiteralPath (Join-Path $storage 'paused')) {
    Write-Output '保留原暂停设置。可由成员本人在 usage.cmd 选 4 恢复。'
} elseif (!$TeamLink -and !(Test-Path -LiteralPath (Join-Path $storage 'device.bin'))) {
    Write-Output '公开安装未启用定时或提交申请。可以在 usage.cmd 选 4 开启本机统计。'
} else {
    $activation = if ($KeepSchedule) { 'update' } else { 'setup' }
    & (Join-Path $cache 'report.ps1') -Mode $activation
    $display = Join-Path $storage 'state.json'
    if (!(Test-Path -LiteralPath (Join-Path $storage 'consent.bin'))) {
        throw '尚未启用。请检查 Windows 计划任务权限和暂停状态。'
    } else {
        if (Test-Path -LiteralPath $display) {
            $latest = Get-Content -Raw -LiteralPath $display | ConvertFrom-Json
            Write-Output "本机状态 $($latest.status)（$($latest.time)）。安装成功和云端确认分别显示。"
            if ($latest.status -eq 'team-pending') { Write-Output '待管理员批准。下次定时检查自动采集，也可打开 usage.cmd 选 1 立即检查审批。' }
            if ($latest.queue.count) { Write-Output "还剩 $($latest.queue.count) 批数据待处理。请保留原绑定和本机数据。" }
        }
    }
}

} finally {
    if ($dataGate) { $dataGate.Dispose() }
    $upgradeLock.Dispose()
}
