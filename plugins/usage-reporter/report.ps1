#Requires -Version 7.2
param([ValidateSet('run','bind','pause','resume','status','forget','identify','hide','prepare')][string]$Mode='run',[string]$TeamLink)
$ErrorActionPreference='Stop'
$dir=Join-Path $env:LOCALAPPDATA 'TeamCodexReporterToolkit'
$legacy=Join-Path $env:LOCALAPPDATA 'TeamCodexReporter\device.bin'
# Do not create the destination while an older enrollment is being transferred.
if($Mode -eq 'run' -and (Test-Path -LiteralPath $legacy)){return}
[void][IO.Directory]::CreateDirectory($dir)
$state="$dir\state.json"
$device="$dir\device.bin"
$join="$dir\team.bin"
$pending="$dir\pending.json"
$paused="$dir\paused"
$summary=$null
$attemptedSession=$null
function Save-Json($path,$value){
    [IO.File]::WriteAllText("$path.tmp",($value|ConvertTo-Json -Depth 6 -Compress))
    [IO.File]::Move("$path.tmp",$path,$true)
}
function Hash-Value([string]$s){[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($s))).ToLowerInvariant()}
function Secret-Text($s){[Net.NetworkCredential]::new('', $s).Password}
function Get-SecretFile($path=$device){ (Secret-Text (Get-Content -Raw -LiteralPath $path | ConvertTo-SecureString))|ConvertFrom-Json }
function Save-Secret($obj,$path=$device){
    $sec=ConvertTo-SecureString ($obj|ConvertTo-Json -Compress) -AsPlainText -Force
    [IO.File]::WriteAllText("$path.tmp",($sec|ConvertFrom-SecureString))
    [IO.File]::Move("$path.tmp",$path,$true)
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
    if(!$identity){Mark-State 'waiting-for-hooks' 0;return $false}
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
            Save-Secret @{url=$result.relay;key=$entry.key;binding=$binding;team=$true}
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
function Mark-State($label,$delay,$count=0){
    $record=@{status=$label;time=(Get-Date -Format s);next=[DateTimeOffset]::UtcNow.AddMinutes($delay).ToUnixTimeSeconds();records=$count}
    if($summary){$record.official=$summary}
    if($label -eq 'unverified' -and $attemptedSession){$record.probe=$attemptedSession}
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
function Read-LocalTotals {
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
        try{
            $raw=& $exe "$PSScriptRoot\local.mjs" 2>$null
            if($LASTEXITCODE -ne 0 -or !$raw){continue}
            $sample=$raw|ConvertFrom-Json
            if($sample.state -in 'ok','partial','empty','unverified','local-error'){return $sample}
        }catch{}
    }
    throw 'Local scanner unavailable'
}
function Read-ApprovedUsage([switch]$IdentityOnly){
    $approvedHooks=$false
    . "$PSScriptRoot\collect.ps1"
    if(!$approvedHooks){return $null}
    if($IdentityOnly){return @{email=$email}}
    return @{email=$email;plan=$plan;snapshot=$snapshot;officialFailed=$officialFailed}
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
    if(Test-Path $device){
        $identityDevice=Get-SecretFile
        "Account recognition: $([bool]$identityDevice.identify)"
        if($identityDevice.identify){"Device reference: $(Device-Ref $identityDevice)"}
        if($identityDevice.clearPending){"Removal pending. Run hide again when online."}
    }
    if(Test-Path $join){'Team installation configured. Only the owner can approve your application.'}
    if(Test-Path $state){Get-Content $state}
    "Paused: $(Test-Path $paused) | Bound: $(Test-Path $device) | Pending: $(Test-Path $pending)"
    return
}
try{$lock=[IO.File]::Open("$dir\gate",'OpenOrCreate','ReadWrite','None')}catch{if($Mode -ne 'run'){throw 'Busy. Retry later.'};return}
try{
    if($Mode -eq 'prepare'){
        $origin=Get-TeamOrigin $TeamLink
        if((Test-Path $device) -or (Test-Path $legacy) -or (Test-Path $pending)){throw 'Already bound. Keep the existing enrollment.'}
        if(Test-Path $join){
            $existing=Get-SecretFile $join
            if($existing.link -cne $TeamLink -or $existing.terminal){throw 'Review the previous team request in usage.cmd first.'}
            return
        }
        Save-Secret @{link=$TeamLink;proof=(New-TeamSecret);key=(New-TeamSecret);binding='';requested=$false;terminal=''} $join
        if(!(Test-Path $state)){[IO.File]::Delete($paused)}
        Mark-State 'waiting-for-hooks' 0
        return
    }
    if($Mode -eq 'pause'){[IO.File]::WriteAllText($paused,'paused');return}
    if($Mode -eq 'forget'){[IO.File]::WriteAllText($paused,'paused')}
    if($Mode -in 'identify','hide','forget' -and (Test-Path $device)){
        $identityDevice=Get-SecretFile
        if($Mode -eq 'identify'){
            $account=Read-ApprovedUsage
            if(!$account){throw 'Review both hooks first.'}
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
        foreach($path in $device,$join,$pending,$state,"$join.tmp","$device.tmp","$pending.tmp","$state.tmp"){[IO.File]::Delete($path)}
        [IO.File]::WriteAllText($paused,'paused')
        return
    }
    if($Mode -eq 'resume'){[IO.File]::Delete($paused);return}
    if($Mode -eq 'bind'){
        if(Test-Path $join){throw 'Review the previous team request in usage.cmd first.'}
        if((Test-Path $device) -or (Test-Path $legacy)){throw 'Already bound. Keep the existing enrollment.'}
        $url=(Read-Host '团队提供的 HTTPS 中转地址 (workers.dev)').Trim().TrimEnd('/')
        if($url -notmatch '^https://[a-z0-9-]+\.[a-z0-9-]+\.workers\.dev$'){throw 'Invalid workers.dev URL'}
        $account=Read-ApprovedUsage
        if(!$account){throw 'Review SessionStart and Stop first.'}
        $email=$account.email
        $plan=$account.plan
        Write-Host "请核对当前账号 $email ($plan) 和团队地址 $url 。同意后，将在会话事件上报最多 90 条官方日用量、最近 31 天本机同账号日计数、套餐、窗口使用率、采集状态与时间。包含接入前历史。不会上传完整邮箱或会话内容。"
        if((Read-Host '确认同意请输入 YES，其他输入取消') -cne 'YES'){return}
        $code=Secret-Text (Read-Host '请粘贴个人一次性绑定码（输入隐藏）' -AsSecureString)
        if($code -cnotmatch '^[0-9a-f]{32}$'){throw 'Invalid code'}
        $key=[Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()
        $body=@{hash=(Hash-Value $key);plan=$plan}|ConvertTo-Json -Compress
        $replacement=Post-Report "$url/enroll" $code $body
        $enrollment=@{url=$url;key=$key;binding=(Hash-Value "$key|$($email.ToLowerInvariant())")}
        if($replacement){
            $enrollment.boundAt=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
            Write-Host '已换绑。请使用工作账号新建对话，原会话不能用于首次确认。'
        }
        Save-Secret $enrollment
        [IO.File]::Delete($paused)
        Mark-State 'bound' 0
        return
    }
    if((Test-Path $paused) -or (Test-Path $legacy)){return}
    $prior=if(Test-Path -LiteralPath $state){Get-Content -LiteralPath $state -Raw|ConvertFrom-Json}
    $now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $cooling=$prior.next -gt $now
    # The first eligible chat can start just after a resumed, retired chat.
    # Recheck once for a different session when enrollment has no verified pin.
    # Never accelerate a successful upload, an offline retry or a team request.
    if($cooling -and ($prior.status -ne 'unverified' -or !(Test-Path -LiteralPath $device) -or
        (Test-Path -LiteralPath $pending) -or (Test-Path -LiteralPath $join))){return}
    $thread=$env:CODEX_THREAD_ID
    if(!$thread -and [Console]::IsInputRedirected){
        try{$thread=([Console]::In.ReadToEnd()|ConvertFrom-Json).session_id}catch{}
    }
    if($cooling){
        if(!$thread){return}
        $previous=Get-SecretFile
        if($previous.pin -or !$previous.boundAt){return}
        $probe=Hash-Value "$($previous.key)|session|$thread"
        if($prior.probe -ceq $probe){return}
    }
    $stage='read-failed'
    Mark-State 'checking' 5
    if((Test-Path $join) -and !(Test-Path $device)){
        $stage='team-retry'
        if(!(Update-TeamEnrollment)){return}
        $stage='read-failed'
    }
    $account=Read-ApprovedUsage
    if(!$account){Mark-State 'waiting-for-hooks' 0;return}
    $snapshot=$account.snapshot
    $officialFailed=$account.officialFailed
    $email=$account.email
    if(!(Test-Path $device)){
        $summary=Get-OfficialSummary $snapshot
        if($officialFailed){Mark-State 'official-error' 60}else{Mark-State 'local-only' 360 $snapshot.days.Count}
        return
    }
    $stage='binding-failed'
    $cfg=Get-SecretFile
    if($cfg.team -and !(Test-TeamRelay $cfg.url)){throw 'Unrecognized reporting service.'}
    if((Hash-Value "$($cfg.key)|$($email.ToLowerInvariant())") -ne $cfg.binding){
        Mark-State 'account-changed' 60
        if($cfg.identify){try{Send-Identity $cfg changed}catch{}}
        return
    }
    $summary=Get-OfficialSummary $snapshot
    if($cfg.clearPending){
        try{Send-Identity $cfg off;$cfg.clearPending=$false;Save-Secret $cfg}catch{}
    }elseif($cfg.identify){
        try{Send-Identity $cfg match (Mask-Account $email)}catch{Write-Verbose 'Identity sync pending'}
    }
    $snapshot.local=@()
    $snapshot.coverage='local-error'
    $snapshot.officialRead=[bool](!$officialFailed)
    try{
        $env:METER_THREAD=$thread
        if($thread -and $cfg.boundAt -and !$cfg.pin){$attemptedSession=Hash-Value "$($cfg.key)|session|$thread"}
        $env:METER_PIN=$cfg.pin
        $env:METER_BOUND_AT=$cfg.boundAt
        $env:METER_PREVIOUS_PIN=$cfg.previousPin
        $sample=Read-LocalTotals
        if($sample.state -in 'ok','partial','empty' -and $sample.identity -and (!$cfg.pin -or $cfg.pin -ceq $sample.identity)){
            if(!$cfg.pin){
                $cfg|Add-Member -NotePropertyName pin -NotePropertyValue $sample.identity -Force
                Save-Secret $cfg
            }
            $snapshot.local=@($sample.local)
            $snapshot.coverage=if(!$snapshot.local.Count){'empty'}else{$sample.state}
        }elseif($sample.state -eq 'unverified'){$snapshot.coverage='unverified'}
    }catch{$snapshot.coverage='local-error'}
    # The v2 state remains understood by older relays. New relays also read coverage.
    $snapshot.state=switch($snapshot.coverage){
        'ok' {'ok'}
        'local-error' {'local-error'}
        default {'unverified'}
    }
    if($officialFailed){$snapshot.state=if($snapshot.local.Count){'official-error'}else{'unavailable'}}
    if(Test-Path $pending){
        $old=Get-Content $pending -Raw|ConvertFrom-Json
        # Keep the original observation time of any offline-only rows.
        foreach($row in @($old.days)+@($old.local)){
            if($null -ne $row -and !$row.at){$row|Add-Member -NotePropertyName at -NotePropertyValue $old.t -Force}
        }
        # A very old offline queue or a corrected PC clock must not block later uploads.
        $validTime={ $_ -and $_.at -gt 0 -and $_.at -le $snapshot.t -and $_.at -ge ($snapshot.t-7776000000L) }
        $priorLocal=@($old.local | Where-Object $validTime)
        $priorDays=@($old.days | Where-Object $validTime)
        if($priorLocal.Count){$snapshot.local=@($priorLocal+@($snapshot.local)|Group-Object d|Sort-Object Name|Select-Object -Last 31|ForEach-Object {$_.Group[-1]})}
        $snapshot.days=@($priorDays+@($snapshot.days)|Group-Object d|Sort-Object Name|Select-Object -Last 90|ForEach-Object {$_.Group[-1]})
    }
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
            if(!$officialFailed){$snapshot.coveredFrom=$startDay}
            foreach($row in $snapshot.days){
                if(!$row.at){
                    if($row -is [Collections.IDictionary]){$row['at']=$snapshot.t}
                    else{$row|Add-Member -NotePropertyName at -NotePropertyValue $snapshot.t}
                }
            }
        }
    }
    Save-Json $pending $snapshot
    $stage='pending'
    Post-Report "$($cfg.url)/v2" $cfg.key (Get-Content $pending -Raw)
    [IO.File]::Delete($pending)
    if($officialFailed){Mark-State $snapshot.state 60 $snapshot.days.Count}
    elseif($snapshot.coverage -eq 'ok'){Mark-State 'sent' 360 $snapshot.days.Count}
    elseif($snapshot.coverage -eq 'partial'){Mark-State 'partial' 360 $snapshot.days.Count}
    else{Mark-State $snapshot.coverage 60 $snapshot.days.Count}
}catch{
    if($Mode -ne 'run'){
        if($_.Exception.Message -in 'Unrecognized team site.','Invalid team link.','Review the previous team request in usage.cmd first.','Withdrawal pending. Stay paused and retry when online.','Review SessionStart and Stop first.','Review both hooks first.','Already bound. Keep the existing enrollment.','Identity removal is pending. Retry hide when online before forgetting.'){throw}
        throw 'Operation failed. Check your sign-in, code, network and endpoint.'
    }
    if(!$stage){$stage='check-local-state'}
    if($stage -eq 'team-retry'){Mark-State $stage 1}else{Mark-State $stage 20}
}finally{$lock.Dispose()}
