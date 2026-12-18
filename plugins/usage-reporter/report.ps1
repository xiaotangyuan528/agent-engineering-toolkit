#Requires -Version 7.2
param([ValidateSet('run','setup','update','check','bind','pause','resume','status','forget','identify','hide','prepare','groups','sources','ungroup')][string]$Mode='run',[string]$TeamLink,[switch]$Scheduled)
$ErrorActionPreference='Stop'
$dir=Join-Path $env:LOCALAPPDATA 'TeamCodexReporterToolkit'
$legacy=Join-Path $env:LOCALAPPDATA 'TeamCodexReporter\device.bin'
# Do not create the destination while an older enrollment is being transferred.
if($Mode -eq 'run' -and (Test-Path -LiteralPath $legacy)){return}
[void][IO.Directory]::CreateDirectory($dir)
if((Get-Item -LiteralPath $dir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Check the reporter folder.'}
foreach($file in Get-ChildItem -LiteralPath $dir -Force -Attributes ReparsePoint){throw 'Check the reporter files.'}
$state="$dir\state.json"
$cadenceFile="$dir\cadence.bin"
$permitFile="$dir\consent.bin"
$permit=$null
$installedNow=$false
$upgradeSample=$false
$cadence=$null
$cfg=$null
$device="$dir\device.bin"
$join="$dir\team.bin"
$pending="$dir\pending.json"
$paused="$dir\paused"
$summary=$null
$enrolling="$dir\enroll.bin"
$script:meterNode=$null
$script:legacyIssue=$false
$script:retryAfter=0
$script:queueInfo=$null
$script:confirmedDelivery=$false
. "$PSScriptRoot\delivery.ps1"
. "$PSScriptRoot\cadence.ps1"
. "$PSScriptRoot\schedule.ps1"
function Write-MeterFile([string]$path,[string]$value){
    $tmp="$path.tmp"
    $stream=[IO.File]::Open($tmp,'Create','Write','None')
    try{
        $bytes=[Text.Encoding]::UTF8.GetBytes($value)
        $stream.Write($bytes,0,$bytes.Length)
        $stream.Flush($true)
    }finally{$stream.Dispose()}
    [IO.File]::Move($tmp,$path,$true)
}
function Save-Json($path,$value){
    Write-MeterFile $path ($value|ConvertTo-Json -Depth 6 -Compress)
}
function Test-MeterBacklog {
    return ((Test-Path -LiteralPath $pending) -or (Test-Path -LiteralPath "$dir\outbox-v1.sqlite") -or
        @(Get-ChildItem -LiteralPath $dir -File | Where-Object Name -Match '^(?:staging|sources)-.+\.bin').Count -gt 0)
}
function Hash-Value([string]$s){[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($s))).ToLowerInvariant()}
function Secret-Text($s){[Net.NetworkCredential]::new('', $s).Password}
function Get-SecretFile($path=$device){ (Secret-Text (Get-Content -Raw -LiteralPath $path | ConvertTo-SecureString))|ConvertFrom-Json }
function Save-Secret($obj,$path=$device){
    $sec=ConvertTo-SecureString ($obj|ConvertTo-Json -Compress -Depth 20) -AsPlainText -Force
    Write-MeterFile $path ($sec|ConvertFrom-SecureString)
}
# Digests pin the approved origins without publishing a team URL or link.
function Get-TeamOrigin([string]$link){
    if($link -cnotmatch '\Ahttps://[a-z0-9-]+\.[a-z0-9-]+\.workers\.dev/join/[0-9a-f]{32}\z'){throw 'Invalid team link.'}
    $origin=([uri]$link).GetLeftPart('Authority')
    if((Hash-Value $origin) -cne 'bab5c075a6c488509327b1c337af52b822ebb09f3324700a3da1d28e6ed9b14c'){throw 'Unrecognized team site.'}
    return $origin
}
function Test-TeamRelay([string]$relay){
    return ($relay -cmatch '\Ahttps://[a-z0-9-]+\.[a-z0-9-]+\.workers\.dev\z' -and
        (Hash-Value $relay) -ceq '3227aaea42047af23d00b3addd9aff18de47d8a81e2b543ce03f4e305a1480f7')
}
# Default only for this team's pinned destination, after approval and a
# fresh account check. A stored zero is a deliberate opt-out, including v0.8.
function Test-DefaultSourceScope($binding){
    if($null -ne $binding.PSObject.Properties['sourceSince']){return $false}
    if($null -ne $binding.PSObject.Properties['groupSince'] -and !$binding.groupSince){return $false}
    return (Test-TeamRelay $binding.url)
}
function Get-SourceWindow([long]$at,[long]$cut){
    $cn=[DateTimeOffset]::FromUnixTimeMilliseconds($at).ToOffset([TimeSpan]::FromHours(8))
    $start=([DateTimeOffset]::new($cn.Date.AddDays(-30),$cn.Offset)).ToUnixTimeMilliseconds()
    return [Math]::Max($cut,[long]$start)
}
function New-TeamSecret {
    [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()
}
function Invoke-TeamRequest($entry,$payload){
    $origin=Get-TeamOrigin $entry.link
    $headers=@{Authorization="Bearer $($entry.proof)";Origin=$origin;'X-Team'='1'}
    $body=$payload | ConvertTo-Json -Compress
    $result=Invoke-RestMethod -Method Post -Uri $entry.link -Headers $headers -ContentType 'application/json' -Body $body `
        -MaximumRedirection 0 -TimeoutSec 12 -SkipHttpErrorCheck -StatusCodeVariable httpCode
    if($httpCode -eq 409){return @{state='conflict'}}
    if($httpCode -eq 404){return @{state='invalid'}}
    if($httpCode -ne 200 -or !$result.state){throw 'Team request unavailable.'}
    return $result
}
function Update-TeamEnrollment {
    $entry=Get-SecretFile $join
    if($entry.terminal){Mark-State ('team-'+$entry.terminal) 360;return $false}
    $identity=Read-ApprovedUsage -IdentityOnly
    if(!$identity){Mark-State 'waiting-for-consent' 0;return $false}
    $address=$identity.email.Trim().ToLowerInvariant()
    $binding=Hash-Value "$($entry.key)|$address"
    if($entry.binding -and $entry.binding -cne $binding){Mark-State 'account-changed' 1;return $false}
    if(!$entry.binding){
        $entry.binding=$binding
        Save-Secret $entry $join
    }
    # A retry after a lost response uses the original proof and device digest.
    $payload=if($entry.requested){@{action='status'}}else{@{action='request';email=$address;device=(Hash-Value $entry.key)}}
    $result=Invoke-TeamRequest $entry $payload
    switch -CaseSensitive ($result.state){
        'approved' {
            if(!(Test-TeamRelay $result.relay)){throw 'Unrecognized reporting service.'}
            $target=@{url=$result.relay;key=$entry.key;binding=$binding;team=$true}
            if($entry.noSources){$target.groupSince=0;$target.sourceSince=0}
            Save-Secret $target
            [IO.File]::Delete($join)
            Mark-State 'bound' 0
            return $true
        }
        {$_ -cin 'pending','paused'} {
            if(!$entry.requested){$entry.requested=$true;Save-Secret $entry $join}
            Mark-State ('team-'+$result.state) 0.25
            return $false
        }
        {$_ -cin 'cancelled','expired','rejected','revoked','invalid','conflict'} {
            $entry.terminal=$result.state
            Save-Secret $entry $join
            Mark-State ('team-'+$result.state) 360
            return $false
        }
        default { throw 'Invalid approval response.' }
    }
}
function Post-Report($address,$token,$payload){
    $res=Invoke-RestMethod -Method Post -Uri $address -Headers @{Authorization="Bearer $token"} -ContentType 'application/json' -Body $payload -MaximumRedirection 0 -TimeoutSec 12
    if(!$res.ok -or ($address.EndsWith('/v2') -and $res.version -ne 2)){throw 'Rejected'}
    if($address.EndsWith('/enroll')){return $res.replacement -is [bool] -and $res.replacement}
}
function Mark-State($label,$delay,$count=0,[switch]$Daily){
    $record=@{status=$label;time=(Get-Date -Format s);next=(Get-MeterClock).AddMinutes($delay).ToUnixTimeSeconds();records=$count}
    if($cadence.next){
        $record.nextSample=[long]$cadence.next
        if($Daily){$record.next=$record.nextSample}
    }
    if($summary){$record.official=$summary}
    if($script:queueInfo){$record.queue=$script:queueInfo}
    if($label -in 'pending','bad-receipt','wait-relay'){$record.failures=[Math]::Min(9,([int]$prior.failures+1))}
    Save-Json $state $record
}
function Get-OfficialSummary($sample){
    $date=[DateTimeOffset]::FromUnixTimeMilliseconds($sample.t).ToOffset([TimeSpan]::FromHours(8)).ToString('yyyy-MM-dd')
    $month=$date.Substring(0,7)
    $days=@{}
    foreach($entry in $sample.days){
        if($entry.d -cmatch '^\d{4}-\d\d-\d\d$' -and $entry.d.StartsWith($month) -and $entry.d -cle $date -and $null -ne $entry.n){
            $days[$entry.d]=[long]$entry.n
        }
    }
    $total=$null
    if($days.Count){$total=[long]0;foreach($n in $days.Values){$total+=$n}}
    return @{date=$date;today=$days[$date];monthKnown=$total;reportedDays=$days.Count;plan=$sample.plan;windowUsedPct=$sample.p}
}
function Get-MeterRuntime {
    # The desktop runtime ships Node next to PowerShell. Other Windows
    # shells may have a different PSHOME or an old node.exe first on PATH.
    $bundled=Join-Path (Split-Path (Split-Path $PSHOME)) 'node\bin\node.exe'
    $paths=@($bundled)
    if(!(Test-Path -LiteralPath $bundled)){
        if(Get-Command Get-AppxPackage -ErrorAction SilentlyContinue){
            try{
                $paths+=@(Get-AppxPackage 'OpenAI.CodexPrimaryRuntime*' -ErrorAction Stop|Sort-Object Version -Descending|
                    ForEach-Object {Join-Path $_.InstallLocation 'dependencies\node\bin\node.exe'})
            }catch{}
        }
        $paths+=@((Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue|Select-Object -First 1).Source)
    }
    foreach($exe in ($paths|Select-Object -Unique)){
        if(!$exe -or !(Test-Path -LiteralPath $exe -PathType Leaf)){continue}
        return $exe
    }
    return $null
}
function Read-LocalTotals {
    $script:meterNode=Get-MeterRuntime
    if(!$script:meterNode){throw 'Local scanner unavailable'}
    $raw=& $script:meterNode "$PSScriptRoot\local.mjs" 2>$null
    if($LASTEXITCODE -or !$raw){throw 'Local scanner unavailable'}
    $sample=$raw|ConvertFrom-Json -Depth 16
    if($sample.state -in 'ok','partial','empty','unverified','local-error'){return $sample}
    throw 'Invalid local totals'
}
function Read-ApprovedUsage([switch]$IdentityOnly){
    if(!$permit){return $null}
    $accountPin=$null
    $readSkip=$null
    . "$PSScriptRoot\collect.ps1"
    if($IdentityOnly -or $readSkip){return @{email=$email;plan=$plan;pin=$accountPin;skip=$readSkip}}
    return @{email=$email;plan=$plan;pin=$accountPin;snapshot=$snapshot;officialFailed=$officialFailed}
}
function Mask-Account([string]$address){
    $parts=$address.ToLowerInvariant().Split('@')
    if($parts.Length -ne 2 -or !$parts[0] -or $parts[1] -notmatch '^[a-z0-9-]+(\.[a-z0-9-]+)+$'){throw 'Unsupported address'}
    $len=[Math]::Min(3,[Math]::Max(0,$parts[0].Length-2))
    $prefix=$parts[0].Substring(0,$len) -replace '[^a-z0-9._+-]',''
    $label=$prefix+'***@'+$parts[1]
    if($label -eq $address){throw 'Cannot mask'}
    return $label
}
function Device-Ref($binding){
    (Hash-Value ('meter:'+(Hash-Value $binding.key))).Substring(0,10).ToUpperInvariant()
}
function Send-Identity($binding,$action,$label){
    $body=@{state=$action}
    if($action -eq 'match'){$body.mask=$label}
    $res=Invoke-RestMethod -Uri "$($binding.url)/identity" -Method Post -Headers @{Authorization="Bearer $($binding.key)"} -Body ($body|ConvertTo-Json -Compress) -ContentType 'application/json' -MaximumRedirection 0 -TimeoutSec 12
    if(!$res.ok -or $res.identity -ne 1){throw 'Identity update failed'}
}
if($Mode -eq 'status'){
    "Schedule authorized: $([bool](Get-MeterPermit))"
    if(Test-Path $device){
        $identityDevice=Get-SecretFile
        "Account recognition: $([bool]$identityDevice.identify)"
        $defaultSources=Test-DefaultSourceScope $identityDevice
        "Source groups: $([bool]($identityDevice.groupSince -or $defaultSources))"
        "All source categories: $([bool]($identityDevice.sourceSince -or $defaultSources))"
        if($defaultSources){Write-Host '  此团队默认启用全来源分组。核实账号后补算近 31 天。'}
        if($identityDevice.sourceSince){
            $first=[DateTimeOffset]::FromUnixTimeMilliseconds([long]$identityDevice.sourceSince).ToOffset([TimeSpan]::FromHours(8))
            Write-Host "  全来源分组起点（北京时间） $($first.ToString('yyyy-MM-dd HH:mm:ss'))"
        }
        if($identityDevice.identify){"Device reference: $(Device-Ref $identityDevice)"}
        if($identityDevice.clearPending){"Removal pending. Run hide again when online."}
    }
    if(Test-Path $join){'Team installation configured. Only the owner can approve your application.'}
    if(Test-Path $state){Get-Content $state}
    if(Test-Path -LiteralPath $cadenceFile){
        $timing=Get-SecretFile $cadenceFile
        if($timing.next){
            $notBefore=[DateTimeOffset]::FromUnixTimeSeconds([long]$timing.next).ToOffset([TimeSpan]::FromHours(8))
            Write-Host "  每日错峰采集，下次最早（北京时间） $($notBefore.ToString('yyyy-MM-dd HH:mm:ss'))，由 Windows 定时触发。"
        }
    }
    "Paused: $(Test-Path $paused) | Bound: $(Test-Path $device) | Legacy pending: $(Test-Path $pending)"
    if($identityDevice -and (Test-Path -LiteralPath "$dir\outbox-v1.sqlite")){
        $status=Invoke-MeterQueue $identityDevice @{action='status'}
        "Pending batches: $($status.stats.count) | Held: $($status.stats.held) | Protocol: $($status.protocol) | Used: $($status.stats.used)%"
        if($status.stats.oldest){"Oldest UTC: $([DateTimeOffset]::FromUnixTimeMilliseconds($status.stats.oldest).ToString('u'))"}
    }
    return
}
try{$lock=[IO.File]::Open("$dir\gate",'OpenOrCreate','ReadWrite','None')}catch{if($Mode -ne 'run'){throw 'Busy. Retry later.'};return}
try{
    if($Mode -eq 'prepare'){
        $origin=Get-TeamOrigin $TeamLink
        if((Test-Path $device) -or (Test-Path $legacy) -or (Test-Path $enrolling) -or (Test-MeterBacklog)){throw 'Already bound. Keep the existing enrollment.'}
        if(Test-Path $join){
            $existing=Get-SecretFile $join
            if($existing.link -cne $TeamLink -or $existing.terminal){throw 'Review the previous team request in usage.cmd first.'}
            return
        }
        Save-Secret @{link=$TeamLink;proof=(New-TeamSecret);key=(New-TeamSecret);binding='';requested=$false;terminal=''} $join
        if(!(Test-Path $state)){[IO.File]::Delete($paused)}
        Mark-State 'waiting-for-consent' 0
        return
    }
    if($Mode -in 'groups','sources','ungroup'){
        if(!(Test-Path -LiteralPath $device)){
            if($Mode -eq 'ungroup' -and (Test-Path -LiteralPath $join)){
                $request=Get-SecretFile $join
                $request|Add-Member -NotePropertyName noSources -NotePropertyValue $true -Force
                Save-Secret $request $join
                Write-Host '本次团队申请已关闭来源分组，绑定后保留此选择。'
                return
            }
            throw 'Bind a device first'
        }
        $current=Get-SecretFile
        $scope=[long]0
        if($Mode -eq 'sources'){
            if($current.sourceSince){Write-Host '已开启全来源分类。输入 HISTORY 可以进一步补传授权范围内的历史。'}
            Write-Host '按日汇总 OpenAI、Custom、其他及未知来源。换绑后续用上一账号的旧对话，按换绑时间暂估，切回旧账号时可能多算。'
            Write-Host '新增内容只有分类代码、判断依据、记录条数及输入、输出、缓存数。不上报对话、代码、网址、登录凭证或原始标识。'
            Write-Host '可重算分组保留 800 天。关闭后停止发送未提交的分类，已入库的历史按保留期处理。'
            $choice=Read-Host '从现在开始请输入 YES。另同意补传最近 31 天内换绑后的可核实记录请输入 HISTORY。其他输入取消'
            if($choice -cnotin 'YES','HISTORY'){return}
            $since=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
            $scope=$since
            if($choice -ceq 'HISTORY'){
                $scope=Get-SourceWindow $since ([long]$current.boundAt)
            }
            if($scope -gt $since){throw 'Check the device clock before enabling sources'}
            if($current.sourceSince -and [long]$current.sourceSince -le $scope){
                Write-Host '当前已覆盖所选范围，保留原设置。'
                return
            }
        }elseif($Mode -eq 'groups'){
            if($current.groupSince){Write-Host '已按本人选择开启来源分组。';return}
            Write-Host "只从开启时间起向已绑定团队补充已核实本账号的每日分类。上传来源类别、来源证据类型、计数依据、去重后数量、输入、输出和缓存数。用途为修复与核对统计规则。"
            Write-Host '来源分组可保留 800 天，前一版本及待核实尝试最多 120 天。关闭后不再发送待传分类，已入库历史按保留期处理。不会发送网址、会话内容、事件编号或其他账号的数量。'
            if((Read-Host '确认开启请输入 YES') -cne 'YES'){return}
            $since=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        }else{$since=0}
        $current|Add-Member -NotePropertyName groupSince -NotePropertyValue $since -Force
        $current|Add-Member -NotePropertyName sourceSince -NotePropertyValue $scope -Force
        Save-Secret $current
        Mark-State 'bound' 0
        Write-Host $(if($scope){'已开启全来源分类，下次达到错峰采集时间后同步。'}elseif($since){'已开启以后采集的来源分组。'}else{'已关闭来源分组。'})
        return
    }
    if($Mode -in 'pause','forget'){
        Disable-MeterSchedule
        if($Mode -eq 'pause'){Write-Host '已暂停，已移除本用户的统计任务。';return}
    }
    if($Mode -in 'setup','update','resume'){
        if($Mode -ne 'resume' -and (Test-Path -LiteralPath $paused)){return}
        if(Test-Path -LiteralPath $legacy){throw 'Check legacy enrollment'}
        if(!(Enable-MeterSchedule -ExistingOnly:($Mode -eq 'update'))){return}
        $installedNow=$Mode -ne 'resume'
        $Mode='run'
    }
    if($Mode -in 'run','check','identify','bind'){
        if((Test-Path -LiteralPath $paused) -or (Test-Path -LiteralPath $legacy)){return}
        $permit=Get-MeterPermit
        if(!$permit){
            if($Mode -ne 'run'){throw 'Use the team installer to enable daily reporting.'}
            # Do not overwrite a previous receipt or the v0.9.0 upgrade marker.
            if(!(Test-Path -LiteralPath $state)){Mark-State 'waiting-for-consent' 0}
            return
        }
    }
    if($Mode -in 'identify','hide','forget' -and (Test-Path $device)){
        $identityDevice=Get-SecretFile
        if($Mode -eq 'identify'){
            $account=Read-ApprovedUsage -IdentityOnly
            if(!$account){throw 'Use the team installer to enable daily reporting.'}
            $email=$account.email
            if((Hash-Value "$($identityDevice.key)|$($email.ToLowerInvariant())") -ne $identityDevice.binding){throw 'Account changed'}
            $label=Mask-Account $email
            Write-Host "Show $label and account match status to team admin via $($identityDevice.url). Device reference: $(Device-Ref $identityDevice). Use hide to remove."
            if((Read-Host 'Type YES to enable account recognition') -cne 'YES'){return}
            $identityDevice|Add-Member -Force -NotePropertyName identify -NotePropertyValue $true
            $identityDevice|Add-Member -Force -NotePropertyName clearPending -NotePropertyValue $false
            Save-Secret $identityDevice
            Send-Identity $identityDevice match $label
            Write-Host 'Account recognition enabled.'
            return
        }
        if($identityDevice.identify -or $identityDevice.clearPending){
            $identityDevice.identify=$false
            $identityDevice|Add-Member -Force -NotePropertyName clearPending -NotePropertyValue $true
            Save-Secret $identityDevice
            try{
                Send-Identity $identityDevice off
                $identityDevice.clearPending=$false
                Save-Secret $identityDevice
            }catch{
                Write-Host 'Local recognition off. Cloud removal pending. Retry hide when online.'
                throw 'Identity removal is pending. Retry hide when online before forgetting.'
            }
        }
    }
    if($Mode -eq 'hide'){return}
    if($Mode -eq 'identify'){throw 'Bind a device first'}
    if($Mode -eq 'forget'){
        if((Test-Path $join) -and !(Test-Path $device)){
            $entry=Get-SecretFile $join
            if($entry.binding -and !$entry.terminal){
                try{
                    $decision=Invoke-TeamRequest $entry @{action='cancel'}
                    if($decision.state -notin 'cancelled','expired','invalid','rejected','revoked','approved','paused'){throw 'Retry'}
                    if($decision.state -in 'approved','paused'){Write-Host 'Already approved. Ask the owner to revoke the device.'}
                }catch{throw 'Withdrawal pending. Stay paused and retry when online.'}
            }
        }
        $recovery=Join-Path $env:LOCALAPPDATA 'TeamCodexReporterToolkit-Recovery'
        if((Test-Path -LiteralPath $recovery -PathType Container) -and
            !((Get-Item -LiteralPath $recovery -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){
            foreach($file in Get-ChildItem -LiteralPath $recovery -File -Force){
                if($file.Name -cmatch '^(?:before-\d+\.\d+\.\d+\.dpapi|upgrade\.json)(?:\.tmp)?$' -and
                   !($file.Attributes -band [IO.FileAttributes]::ReparsePoint)){[IO.File]::Delete($file.FullName)}
            }
        }
        foreach($item in Get-ChildItem -LiteralPath $dir -File -Force){
            if($item.Name -cmatch '^(?:(?:staging|sources)-[a-f0-9]{32}\.bin(?:\.tmp)?|outbox-v1\.sqlite(?:-shm|-wal|-journal)?|enroll\.bin(?:\.tmp)?)$'){
                [IO.File]::Delete($item.FullName)
            }
        }
        foreach($path in $device,$join,$pending,$state,$cadenceFile,"$cadenceFile.tmp","$join.tmp","$device.tmp","$pending.tmp","$state.tmp"){[IO.File]::Delete($path)}
        [IO.File]::WriteAllText($paused,'paused')
        return
    }
    if($Mode -eq 'bind'){
        if(Test-Path $join){throw 'Review the previous team request in usage.cmd first.'}
        if((Test-Path $device) -or (Test-Path $legacy) -or (Test-MeterBacklog)){throw 'Already bound. Keep the existing enrollment.'}
        $url=(Read-Host '团队提供的 HTTPS 中转地址 (workers.dev)').Trim().TrimEnd('/')
        if($url -notmatch '^https://[a-z0-9-]+\.[a-z0-9-]+\.workers\.dev$'){throw 'Invalid workers.dev URL'}
        $account=Read-ApprovedUsage -IdentityOnly
        if(!$account){throw 'Use the team installer to enable daily reporting.'}
        $email=$account.email
        $plan=$account.plan
        if(Test-TeamRelay $url){
            Write-Host '该团队默认按日补算近 31 天内能核实归属的 OpenAI、Custom、其他和未知来源。输入、输出、缓存、条数和分类依据供云端重算。可在 usage.cmd 选 9 关闭。'
        }
        Write-Host "请核对当前账号 $email ($plan) 和团队地址 $url 。同意后，将每日错峰采集并上报最多 90 条官方日用量、最近 31 天本机同账号日计数、套餐、窗口使用率、采集状态与时间。包含接入前历史。不会上传完整邮箱或会话内容。"
        if((Read-Host '确认同意请输入 YES，其他输入取消') -cne 'YES'){return}
        $code=Secret-Text (Read-Host '请粘贴个人一次性绑定码（输入隐藏）' -AsSecureString)
        if($code -cnotmatch '^[0-9a-f]{32}$'){throw 'Invalid code'}
        if(Test-Path -LiteralPath $enrolling){
            $reserved=Get-SecretFile $enrolling
            $key=$reserved.key
            if($reserved.url -cne $url -or $reserved.code -cne (Hash-Value $code) -or $reserved.binding -cne (Hash-Value "$key|$($email.ToLowerInvariant())")){throw 'Enrollment changed'}
        }else{
            $key=New-TeamSecret
            Save-Secret @{url=$url;key=$key;code=(Hash-Value $code);binding=(Hash-Value "$key|$($email.ToLowerInvariant())")} $enrolling
        }
        $body=@{hash=(Hash-Value $key);plan=$plan;recover=$true}|ConvertTo-Json -Compress
        $replacement=Post-Report "$url/enroll" $code $body
        $enrollment=@{url=$url;key=$key;binding=(Hash-Value "$key|$($email.ToLowerInvariant())")}
        if($replacement){
            $enrollment.boundAt=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
            Write-Host '已换绑。请保持工作账号登录。'
        }
        Save-Secret $enrollment
        # The member confirmed this exact destination above. Re-scope only the
        # existing local grant. This path cannot create or enable a task.
        $permit.scope=Get-MeterConsentScope
        Save-Secret $permit $permitFile
        [IO.File]::Delete($enrolling)
        [IO.File]::Delete($paused)
        Mark-State 'bound' 0
        return
    }
    if((Test-Path $paused) -or (Test-Path $legacy)){return}
    $prior=if(Test-Path -LiteralPath $state){Get-Content -LiteralPath $state -Raw|ConvertFrom-Json}
    $nowAt=Get-MeterClock
    $now=$nowAt.ToUnixTimeSeconds()
    $manualCheck=$Mode -eq 'check'
    $Mode='run'
    $cooling=$prior.next -gt $now
    if($cooling -and !$manualCheck -and $prior.status -notin 'sent','partial','empty','unverified','local-error','local-only','official-error','unavailable','delivered'){return}
    if((Test-Path $join) -and !(Test-Path $device)){
        if($Scheduled -and $prior.status -in 'team-pending','team-retry','team-paused'){
            # A logon before today's slot must not poll on every sign-in.
            $last=Get-MeterDay ([DateTimeOffset]::Parse($prior.time))
            $today=Get-MeterDay $nowAt
            if($last -cge $today -or $now -lt (Get-MeterSlot $permit.seed $today)){return}
        }
        $stage='team-retry'
        if(!(Update-TeamEnrollment)){return}
        if(!(Get-MeterPermit)){throw 'Team scope changed'}
        $prior=$null
    }
    $stage='check-local-state'
    $cfg=if(Test-Path -LiteralPath $device){Get-SecretFile}
    if($cfg.team -and !(Test-TeamRelay $cfg.url)){throw 'Unrecognized reporting service.'}
    $cadence=Read-MeterCadence $prior $cfg
    $summary=$cadence.summary
    if(Update-MeterWindow $cadence $nowAt){Save-Secret $cadence $cadenceFile}
    # Only a verified, explicitly activated team package may advance today's
    # read. A reinstall of the same package, a logon or a resume cannot.
    $teamDevice=$cfg -and (Test-TeamRelay $cfg.url)
    $upgradeSample=$installedNow -and $teamDevice -and $cadence.reportedBundle -cne $permit.bundle
    $due=Test-MeterDue $cadence $nowAt -Upgrade:$upgradeSample
    $repair=!$due -and $teamDevice -and $cadence.day -ceq (Get-MeterDay $nowAt) -and
        ($upgradeSample -or ($cadence.repair -and ($cfg.sourceSince -or (Test-DefaultSourceScope $cfg))))
    $retry=$cfg -and ([int]$prior.queue.count -gt [int]$prior.queue.held -or (Test-Path -LiteralPath $pending) -or
        @(Get-MeterStaging).Count -gt 0)
    if(!$due -and !$repair -and !$retry -and $cfg -and (!$prior -or
       $prior.status -in 'pending','checking','queue-full','bad-receipt','wait-relay','queue-error','binding-rejected','bound') -and
       (Test-Path -LiteralPath "$dir\outbox-v1.sqlite")){
        # After a crash the display cache may be absent. Inspect the local
        # queue first so an empty database never causes an extra account RPC.
        $q=Invoke-MeterQueue $cfg @{action='status'}
        $retry=[int]$q.stats.count -gt [int]$q.stats.held
        if(!$retry -and $cadence.day){Finish-MeterDelivery;return}
    }
    if(!$due -and !$repair -and !$retry){
        if(!$cadence.day -and $prior.nextSample -ne $cadence.next){Mark-State 'scheduled' 0 0 -Daily}
        elseif($prior -and $prior.nextSample -ne $cadence.next){
            $prior|Add-Member -NotePropertyName nextSample -NotePropertyValue $cadence.next -Force
            Save-Json $state $prior
        }
        return
    }
    $stage='read-failed'
    Mark-State 'checking' 5
    if(Test-Path -LiteralPath $paused){return}
    $account=Read-ApprovedUsage -IdentityOnly:(!$due)
    if(!$account){Mark-State 'waiting-for-consent' 0;return}
    $email=$account.email
    if($cfg -and (Hash-Value "$($cfg.key)|$($email.ToLowerInvariant())") -cne $cfg.binding){
        Mark-State 'account-changed' 60
        if($cfg.identify){try{Send-Identity $cfg changed}catch{}}
        return
    }
    if(Test-MeterPinConflict $cfg $account.pin){Mark-State 'unverified' 60;return}
    if($account.skip){
        if($account.skip -eq 'unverified'){Mark-State 'unverified' 60}
        return
    }
    if(!$due -and !$repair){
        # A delivery retry verifies login and member consent, but never reads
        # account usage, checks the rate window, or scans the local logs.
        Import-MeterSnapshots $cfg
        $queue=Invoke-MeterQueue $cfg @{action='status'}
        if($queue.stats.count -gt $queue.stats.held){Send-MeterQueue $cfg}
        Finish-MeterDelivery
        return
    }
    if($repair){
        $snapshot=@{days=@();p=$null;t=(Get-MeterClock).ToUnixTimeMilliseconds();plan=$account.plan;localOnly=$true}
        $officialFailed=$false
    }else{
        $snapshot=$account.snapshot
        $officialFailed=$account.officialFailed
        $summary=Get-OfficialSummary $snapshot
    }
    if(!$cfg){
        Set-MeterOutcome $(if($officialFailed){'official-error'}else{'local-only'}) $summary $snapshot.days.Count
        Mark-State $cadence.outcome 0 $snapshot.days.Count -Daily
        return
    }
    $stage='binding-failed'
    if(Test-DefaultSourceScope $cfg){
        $start=Get-SourceWindow ([long]$snapshot.t) ([long]$cfg.boundAt)
        if($start -gt $snapshot.t){throw 'Check the device clock before enabling sources'}
        $cfg|Add-Member -NotePropertyName groupSince -NotePropertyValue ([long]$snapshot.t) -Force
        $cfg|Add-Member -NotePropertyName sourceSince -NotePropertyValue $start -Force
        Save-Secret $cfg
    }
    if($cfg.clearPending){
        try{Send-Identity $cfg off;$cfg.clearPending=$false;Save-Secret $cfg}catch{}
    }elseif($cfg.identify){
        try{Send-Identity $cfg match (Mask-Account $email)}catch{Write-Verbose 'Identity sync pending'}
    }
    $snapshot.local=@()
    $snapshot.coverage='local-error'
    $snapshot.officialRead=[bool](!$officialFailed -and !$repair)
    # When grouping was explicitly declined, a same-day upgrade acknowledges
    # the new version only. Never scan extra categories or change their scope.
    $receiptOnly=$repair -and !$cfg.sourceSince
    if($receiptOnly){$snapshot.coverage='unverified'}
    else{
        try{
            $env:METER_THREAD=$null
            $env:METER_GROUP_SINCE=[string]$cfg.groupSince
            $env:METER_SOURCE_SINCE=[string]$cfg.sourceSince
            $env:METER_SCAN_AT=[string]$snapshot.t
            if($cfg.sourceSince){$snapshot.sourceSince=[long]$cfg.sourceSince}
            if($cfg.groupSince){$snapshot.groupSince=[long]$cfg.groupSince}
            $env:METER_PIN=if($account.pin){$account.pin}elseif(!$cfg.previousPin){$cfg.pin}
            $env:METER_BOUND_AT=$cfg.boundAt
            # A cached pin alone cannot authorize an estimate across a rebind.
            $env:METER_PREVIOUS_PIN=if(Test-TeamRelay $cfg.url){$cfg.previousPin}else{$null}
            $sample=Read-LocalTotals
            if($sample.state -in 'ok','partial','empty' -and $env:METER_PIN -and $env:METER_PIN -ceq $sample.identity){
                if(!$cfg.pin){
                    $cfg|Add-Member -NotePropertyName pin -NotePropertyValue $sample.identity -Force
                    Save-Secret $cfg
                }
                $snapshot.local=@($sample.local)
                $snapshot.coverage=if(!$snapshot.local.Count){'empty'}else{$sample.state}
            }elseif($sample.state -eq 'unverified'){$snapshot.coverage='unverified'}
        }catch{$snapshot.coverage='local-error'}
    }
    # The v2 state remains understood by older relays. New relays also read coverage.
    $snapshot.state=switch($snapshot.coverage){
        'ok' {'ok'}
        'local-error' {'local-error'}
        default {'unverified'}
    }
    if($officialFailed){$snapshot.state=if($snapshot.local.Count){'official-error'}else{'unavailable'}}
    if($cfg.boundAt){
        # A replacement account must not overwrite earlier amounts, including
        # rows merged from a retry. Align the cutoff with the dashboard's China date.
        $cutover=[DateTimeOffset]::FromUnixTimeMilliseconds([long]$cfg.boundAt).ToOffset([TimeSpan]::FromHours(8))
        $startDay=$cutover.ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
        $sampleTime=[DateTimeOffset]::FromUnixTimeMilliseconds([long]$snapshot.t).ToOffset([TimeSpan]::FromHours(8))
        if($cutover -gt $sampleTime){throw 'Invalid account change time'}
        $snapshot.days=@($snapshot.days | Where-Object { $_.d -cge $startDay })
        $snapshot.local=@($snapshot.local | Where-Object { $_.d -cge $startDay })
        if(!$snapshot.local.Count -and $snapshot.coverage -in 'ok','partial'){
            $snapshot.coverage='empty'
            $snapshot.state=if($officialFailed){'unavailable'}else{'unverified'}
        }
        if($sampleTime.Date -lt $cutover.Date.AddDays(30)){
            # v2 interprets officialRead=true as a full 31-day coverage check.
            # Tag visible rows with their read time, without generating false
            # missing observations for dates belonging to the previous account.
            $snapshot.officialRead=$false
            if(!$officialFailed -and !$repair){$snapshot.coveredFrom=$startDay}
            foreach($row in $snapshot.days){
                if(!$row.at){
                    if($row -is [Collections.IDictionary]){$row['at']=$snapshot.t}
                    else{$row|Add-Member -NotePropertyName at -NotePropertyValue $snapshot.t}
                }
            }
        }
    }
    # A failed local scan can still acknowledge the version. Keep the error
    # in coverage, without inventing a zero or a second official observation.
    if($repair -and $snapshot.state -eq 'local-error'){$snapshot.state='unverified'}
    $outcome=if($receiptOnly){$cadence.outcome}elseif($officialFailed){$snapshot.state}elseif($snapshot.coverage -eq 'ok'){'sent'}else{$snapshot.coverage}
    $sampleCount=if($repair){$cadence.count}else{$snapshot.days.Count}
    $stage='queue-error'
    try{
        if(@(Get-MeterStaging).Count -ge 20){
            Import-MeterSnapshots $cfg
        }
        Save-MeterSnapshot $cfg $snapshot
        Set-MeterOutcome $outcome $summary $sampleCount
        Import-MeterSnapshots $cfg
    }catch{
        if($script:stage -ne 'queue-full'){throw}
        # Make room by delivering earlier batches. The new sealed file, if
        # present, will be imported on the next event.
        Send-MeterQueue $cfg
        Mark-State 'queue-full' 5
        return
    }
    Send-MeterQueue $cfg
    Finish-MeterDelivery
}catch{
    if($Mode -in 'setup','update','resume','pause','forget' -and $_.Exception.Message -notin 'Withdrawal pending. Stay paused and retry when online.','Identity removal is pending. Retry hide when online before forgetting.'){
        throw '请在当前 Windows 用户下检查任务计划程序权限、任务名称和插件文件。可用 usage.cmd 重试。'
    }
    if($Mode -ne 'run'){
        if($_.Exception.Message -in 'Unrecognized team site.','Invalid team link.','Review the previous team request in usage.cmd first.','Withdrawal pending. Stay paused and retry when online.','Use the team installer to enable daily reporting.','A different Windows task uses this name. No task was changed.','Already bound. Keep the existing enrollment.','Identity removal is pending. Retry hide when online before forgetting.'){throw}
        throw 'Operation failed. Check your sign-in, code, network and endpoint.'
    }
    if(!$stage){$stage='check-local-state'}
    if($stage -eq 'team-retry'){Mark-State $stage 1}
    elseif($stage -in 'pending','bad-receipt','wait-relay'){
        $exponent=[Math]::Min(6,[int]$prior.failures)
        $delay=[Math]::Min(360,5*[Math]::Pow(2,$exponent)+(Get-Random -Maximum 5))
        Mark-State $stage ([Math]::Max([double]$delay,[double]$script:retryAfter))
    }elseif($stage -in 'sequence-conflict','device-conflict','queue-locked','binding-rejected','newer-storage'){Mark-State $stage 360}
    else{Mark-State $stage 20}
}finally{$lock.Dispose()}
