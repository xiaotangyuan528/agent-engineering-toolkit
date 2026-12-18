# A member's explicit team installation enables daily sampling. A marketplace
# listing, menu launch or passive upgrade never provisions a scheduled task.
# A local grant pins the installed code, Windows profile and team destination.
function Get-MeterBundleHash {
    $names=@('.codex-plugin/plugin.json','background.js','cadence.ps1','collect.ps1','delivery.ps1','dispatch.ps1','local.mjs','menu.ps1','outbox.mjs','report.ps1','schedule.ps1','usage.cmd')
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
       [string]$found.Principal.LogonType -ne 'Interactive' -or [string]$found.Principal.RunLevel -ne 'Limited' -or
       $found.Actions.Count -ne 1 -or !(Test-ReporterAction $found.Actions[0] ((Split-Path -Parent $PSScriptRoot)+'\'))){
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
    # Keep the task visible to the member. Only the process runs without a console.
    $exe=Join-Path $env:SystemRoot 'System32\wscript.exe'
    $entry=Join-Path $PSScriptRoot 'background.js'
    $action=New-ScheduledTaskAction -Execute $exe -Argument ('//B //NoLogo //E:JScript "'+$entry+'"')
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
function Enable-MeterSchedule([switch]$ExistingOnly) {
    $owner=Get-MeterTaskOwner
    $existing=Get-MeterTask $owner
    if($ExistingOnly -and (!$existing.Settings.Enabled -or (Test-Path -LiteralPath $paused))){throw 'No enabled schedule to update'}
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
    Write-Host "正在为当前 Windows 用户启用每日错峰统计。计划任务 $($owner.name) ，可用 usage.cmd 选 3 暂停并移除。"
    if($bundle -cne (Get-MeterBundleHash) -or $scope -cne (Get-MeterConsentScope)){throw 'Installation changed'}
    $definition=New-MeterTaskDefinition $owner $seed
    $existing=Get-MeterTask $owner
    if($ExistingOnly){
        # Upgrade only the action. Never recreate a missing task or replace the
        # user's triggers, settings, permissions or principal during an update.
        if(!$existing.Settings.Enabled -or $existing.Triggers.Count -ne 2){
            throw 'Unexpected task action'
        }
        $null=Set-ScheduledTask -TaskName $owner.name -TaskPath '\' -Action $definition.Actions -ErrorAction Stop
    }elseif($existing){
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
