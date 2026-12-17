# The only setup entry is an interactive, default-No confirmation. No unattended
# switch can grant permission. The authorization is tied to one install and team.
function Get-MeterBundleHash {
    $names=@('.codex-plugin/plugin.json','cadence.ps1','collect.ps1','delivery.ps1','dispatch.ps1','local.mjs','menu.ps1','outbox.mjs','report.ps1','schedule.ps1','usage.cmd')
    $root=Get-Item -LiteralPath $PSScriptRoot -Force
    $items=@(Get-ChildItem -LiteralPath $PSScriptRoot -Force -Recurse)
    if(($root.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
       @($items|Where-Object {$_.Attributes -band [IO.FileAttributes]::ReparsePoint}).Count -or
       @($items|Where-Object {!$_.PSIsContainer}).Count -ne $names.Count){throw 'Review reporter files'}
    $lines=foreach($name in $names){
        $digest=(Get-FileHash -LiteralPath (Join-Path $PSScriptRoot $name) -Algorithm SHA256).Hash.ToLowerInvariant()
        "$name $digest"
    }
    return Hash-Value ($lines -join [char]10)
}
function Get-MeterConsentScope {
    # Approval converts the application into a device with the same key.
    $target='local'
    if(Test-Path -LiteralPath $device){
        $item=Get-SecretFile $device
        if(!$item.key -or !$item.url){throw 'Check team binding'}
        $target=if(Test-TeamRelay $item.url){"team/$($item.key)"}else{"manual/$($item.url)/$($item.key)"}
    }elseif(Test-Path -LiteralPath $join){
        $item=Get-SecretFile $join
        $null=Get-TeamOrigin $item.link
        if(!$item.key){throw 'Check team application'}
        $target="team/$($item.key)"
    }
    $profile=if($env:CODEX_HOME){$env:CODEX_HOME}else{Join-Path $HOME '.codex'}
    $profile=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($profile)).ToLowerInvariant()
    return Hash-Value "schedule-v1|$profile|$($PSScriptRoot.ToLowerInvariant())|$target"
}
function Get-MeterPermit {
    if(!(Test-Path -LiteralPath $permitFile)){return $null}
    try{
        $saved=Get-SecretFile $permitFile
        if($saved.v -eq 1 -and $saved.seed -cmatch '^[a-f0-9]{64}$' -and
           $saved.scope -ceq (Get-MeterConsentScope) -and $saved.bundle -ceq (Get-MeterBundleHash)){return $saved}
    }catch{}
    return $null
}
function Get-MeterTaskOwner {
    $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
    $sid=$identity.User.Value
    $name='Codex Team Usage - '+(Hash-Value $sid).Substring(0,12)
    return @{sid=$sid;user=$identity.Name;name=$name;description='Codex Team Usage | usage-reporter@agent-engineering-toolkit | '+$sid}
}
function Get-MeterTask($owner){
    $matchesFound=@(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop|Where-Object {$_.TaskName -ieq $owner.name})
    if(!$matchesFound.Count){return $null}
    $found=$matchesFound[0]
    # The Windows provider may return an unqualified principal name even when
    # registration uses the SID. Resolve the identity before modifying anything.
    $taskSid=[string]$found.Principal.UserId
    if($taskSid -and $taskSid -notmatch '^S-1-'){
        $taskSid=[Security.Principal.NTAccount]::new($taskSid).Translate([Security.Principal.SecurityIdentifier]).Value
    }
    if($matchesFound.Count -ne 1 -or $found.Description -cne $owner.description -or
       $taskSid -cne $owner.sid -or
       [string]$found.Principal.LogonType -ne 'Interactive' -or [string]$found.Principal.RunLevel -ne 'Limited'){
        throw 'A different Windows task uses this name. No task was changed.'
    }
    return $found
}
function New-MeterTaskDefinition($owner,[string]$seed){
    $now=Get-MeterClock
    $start=Get-MeterSlot $seed (Get-MeterDay $now)
    $dayTime=[DateTimeOffset]::FromUnixTimeSeconds($start).LocalDateTime
    $delay=[TimeSpan]::FromMinutes(15)
    $daily=New-ScheduledTaskTrigger -Daily -At $dayTime -RandomDelay $delay
    $logon=New-ScheduledTaskTrigger -AtLogOn -User $owner.sid
    # Logon triggers have Delay, not the calendar trigger's RandomDelay.
    $offset=30+([Convert]::ToUInt32((Hash-Value "login/$seed").Substring(0,8),16) % 870)
    $logon.Delay="PT${offset}S"
    $user=New-ScheduledTaskPrincipal -UserId $owner.sid -LogonType Interactive -RunLevel Limited
    $settings=New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::FromMinutes(10))
    $exe=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    # The inbox shell locates the current Store-installed PowerShell 7.
    # Only the Codex runtime loads package files. Do not change execution policy.
    $entry=(Join-Path $PSScriptRoot 'dispatch.ps1').Replace("'","''")
    $launch=@'
$p=Get-AppxPackage 'OpenAI.CodexPrimaryRuntime*' | Sort-Object Version -Descending | ForEach-Object { Join-Path $_.InstallLocation 'dependencies\native\powershell\pwsh.exe' } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
if(!$p){exit 2}
& $p -NoProfile -NonInteractive -File 'ENTRYPOINT'
exit $LASTEXITCODE
'@
    $launch=($launch -replace '\r?\n','; ').Replace('ENTRYPOINT',$entry)
    $action=New-ScheduledTaskAction -Execute $exe -Argument ('-NoProfile -NonInteractive -Command "'+$launch+'"')
    return New-ScheduledTask -Action $action -Trigger @($daily,$logon) -Principal $user -Settings $settings -Description $owner.description
}
function Disable-MeterSchedule {
    # Revoke access even when Task Scheduler is unavailable. A surviving trigger
    # cannot read accounts or send usage with a paused or revoked grant.
    [IO.File]::WriteAllText($paused,'paused')
    [IO.File]::Delete($permitFile)
    [IO.File]::Delete("$permitFile.tmp")
    $owner=Get-MeterTaskOwner
    $task=Get-MeterTask $owner
    if($task){Unregister-ScheduledTask -InputObject $task -Confirm:$false -ErrorAction Stop}
}
function Confirm-MeterSchedule([string]$timeText){
    if(![Environment]::UserInteractive){throw 'Open usage.cmd from your Windows desktop.'}
    Add-Type -AssemblyName System.Windows.Forms
    $intro='仅在本机保存官方用量摘要，不会申请团队或上传。'
    $scope=''
    if((Test-Path -LiteralPath $device) -or (Test-Path -LiteralPath $join)){
        if(Test-Path -LiteralPath $device){
            $boundDevice=Get-SecretFile $device
            $intro="沿用已绑定的团队和账号。上报至 $($boundDevice.url)"
            $groups=$boundDevice.sourceSince -or (Test-DefaultSourceScope $boundDevice)
        }else{
            $request=Get-SecretFile $join
            $intro="向 $(Get-TeamOrigin $request.link) 提交 Codex 完整登录邮箱和随机设备密钥摘要。管理员批准前不上传用量。"
            $groups=!$request.noSources
        }
        $scope="上报最多 90 条官方每日用量和近 31 天同账号本机日统计、套餐、主窗口使用率、采集时间、覆盖状态及版本。可能包含接入前历史。"
        if($groups){$scope+="按 OpenAI、Custom、其他、未知来源汇总分类依据、条数及输入、输出、缓存数。换绑后只补算可核实的新账号数据。分类最多保留 800 天。"}
        else{$scope+="保留原有来源设置，不开启全来源。"}
        if($boundDevice.identify){$scope+='沿用已开启的脱敏邮箱识别。'}
    }
    $message=@"
$intro

$scope
不上传对话、代码、路径、服务网址或 Codex 登录凭证。

确认后，在当前 Windows 用户下创建可见的“Codex Team Usage”计划任务。首次绑定成功后采集一次，以后每天北京时间 $timeText 起随机延迟最多 15 分钟。错过时可在登录或唤醒后补跑。当天已采集则不重复查官方用量。

可在 usage.cmd 选 3 暂停并移除任务，选 7 清除绑定。选择“否”不启用。

是否同意并启用？
"@
    $reply=[Windows.Forms.MessageBox]::Show($message,'Codex 团队用量统计 · 确认启用',
        [Windows.Forms.MessageBoxButtons]::YesNo,[Windows.Forms.MessageBoxIcon]::Information,
        [Windows.Forms.MessageBoxDefaultButton]::Button2,[Windows.Forms.MessageBoxOptions]::DefaultDesktopOnly)
    return ($reply -eq [Windows.Forms.DialogResult]::Yes)
}
function Enable-MeterSchedule {
    $owner=Get-MeterTaskOwner
    $existing=Get-MeterTask $owner
    $saved=Get-MeterPermit
    if($saved -and $existing -and $existing.Settings.Enabled -and !(Test-Path -LiteralPath $paused)){
        Write-Host '当前版本已启用，无需重复安装。'
        return $false
    }
    $seed=if(Test-Path -LiteralPath $cadenceFile){(Get-SecretFile $cadenceFile).seed}elseif($saved){$saved.seed}else{New-TeamSecret}
    if($seed -cnotmatch '^[a-f0-9]{64}$'){throw 'Check the sampling schedule'}
    $scope=Get-MeterConsentScope
    $bundle=Get-MeterBundleHash
    $secs=Get-MeterSlot $seed (Get-MeterDay (Get-MeterClock))
    $timeText=[DateTimeOffset]::FromUnixTimeSeconds($secs).ToOffset([TimeSpan]::FromHours(8)).ToString('HH:mm:ss')
    if(!(Confirm-MeterSchedule $timeText)){
        Write-Host '未启用。稍后可打开 usage.cmd 继续。'
        return $false
    }
    if($bundle -cne (Get-MeterBundleHash) -or $scope -cne (Get-MeterConsentScope)){throw 'Installation changed'}
    $definition=New-MeterTaskDefinition $owner $seed
    $existing=Get-MeterTask $owner
    if($existing){
        $null=Set-ScheduledTask -TaskName $owner.name -TaskPath '\' -Action $definition.Actions -Trigger $definition.Triggers -Settings $definition.Settings -Principal $definition.Principal -ErrorAction Stop
    }else{
        $null=Register-ScheduledTask -TaskName $owner.name -TaskPath '\' -InputObject $definition -ErrorAction Stop
    }
    $confirmed=Get-MeterTask $owner
    if(!$confirmed -or !$confirmed.Settings.Enabled -or $confirmed.Actions.Count -ne 1 -or
        $confirmed.Actions[0].Execute -ine $definition.Actions[0].Execute -or
        $confirmed.Actions[0].Arguments -cne $definition.Actions[0].Arguments -or $confirmed.Triggers.Count -ne 2){
        throw 'Verify the scheduled task in Windows'
    }
    Save-Secret @{v=1;seed=$seed;scope=$scope;bundle=$bundle} $permitFile
    [IO.File]::Delete($paused)
    Write-Host "已启用 $($owner.name) 。每天北京时间 $timeText 起错峰，错过后可补跑。"
    return $true
}
