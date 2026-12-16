#Requires -Version 7.2
param([ValidateSet('run','bind','pause','resume','status','forget','identify','hide')][string]$Mode='run')
$ErrorActionPreference='Stop'
$dir=Join-Path $env:LOCALAPPDATA 'TeamCodexReporterToolkit'
[void][IO.Directory]::CreateDirectory($dir)
$state="$dir\state.json"
$device="$dir\device.bin"
$pending="$dir\pending.json"
$paused="$dir\paused"
$legacy=Join-Path $env:LOCALAPPDATA 'TeamCodexReporter\device.bin'
$summary=$null
function Save-Json($path,$value){
    [IO.File]::WriteAllText("$path.tmp",($value|ConvertTo-Json -Depth 6 -Compress))
    [IO.File]::Move("$path.tmp",$path,$true)
}
function Hash-Value([string]$s){[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($s))).ToLowerInvariant()}
function Secret-Text($s){[Net.NetworkCredential]::new('', $s).Password}
function Get-SecretFile { (Secret-Text (Get-Content -Raw $device | ConvertTo-SecureString))|ConvertFrom-Json }
function Save-Secret($obj){
    $sec=ConvertTo-SecureString ($obj|ConvertTo-Json -Compress) -AsPlainText -Force
    [IO.File]::WriteAllText("$device.tmp",($sec|ConvertFrom-SecureString))
    [IO.File]::Move("$device.tmp",$device,$true)
}
function Post-Report($address,$token,$payload){
    $res=Invoke-RestMethod -Method Post -Uri $address -Headers @{Authorization="Bearer $token"} -ContentType 'application/json' -Body $payload -MaximumRedirection 0 -TimeoutSec 12
    if(!$res.ok -or ($address.EndsWith('/v2') -and $res.version -ne 2)){throw 'Rejected'}
}
function Mark-State($label,$delay,$count=0){
    $record=@{status=$label;time=(Get-Date -Format s);next=[DateTimeOffset]::UtcNow.AddMinutes($delay).ToUnixTimeSeconds();records=$count}
    if($summary){$record.official=$summary}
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
function Read-ApprovedUsage {
    $approvedHooks=$false
    . "$PSScriptRoot\collect.ps1"
    if(!$approvedHooks){return $null}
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
    if(Test-Path $state){Get-Content $state}
    "Paused: $(Test-Path $paused) | Bound: $(Test-Path $device) | Pending: $(Test-Path $pending)"
    return
}
try{$lock=[IO.File]::Open("$dir\gate",'OpenOrCreate','ReadWrite','None')}catch{if($Mode -ne 'run'){throw 'Busy. Retry later.'};return}
try{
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
        foreach($path in $device,$pending,$state,"$device.tmp","$pending.tmp","$state.tmp"){[IO.File]::Delete($path)}
        [IO.File]::WriteAllText($paused,'paused')
        return
    }
    if($Mode -eq 'resume'){[IO.File]::Delete($paused);return}
    if($Mode -eq 'bind'){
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
        Post-Report "$url/enroll" $code $body
        Save-Secret @{url=$url;key=$key;binding=(Hash-Value "$key|$($email.ToLowerInvariant())")}
        [IO.File]::Delete($paused)
        Mark-State 'bound' 0
        return
    }
    if((Test-Path $paused) -or (Test-Path $legacy)){return}
    if((Test-Path $state) -and (Get-Content $state -Raw|ConvertFrom-Json).next -gt [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()){return}
    $stage='read-failed'
    Mark-State 'checking' 5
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
    $snapshot.state='local-error'
    try{
        $env:METER_THREAD=$env:CODEX_THREAD_ID
        if(!$env:METER_THREAD -and !$cfg.pin -and [Console]::IsInputRedirected){
            $env:METER_THREAD=([Console]::In.ReadToEnd()|ConvertFrom-Json).session_id
        }
        $env:METER_PIN=$cfg.pin
        $nodePath=Join-Path (Split-Path (Split-Path $PSHOME)) 'node\bin\node.exe'
        if(!(Test-Path $nodePath)){ $nodePath=(Get-Command node.exe -CommandType Application).Source }
        $sample= & $nodePath "$PSScriptRoot\local.mjs" | ConvertFrom-Json
        if($sample.state -eq 'ok' -and $sample.identity){
            if(!$cfg.pin){
                $cfg|Add-Member -NotePropertyName pin -NotePropertyValue $sample.identity
                Save-Secret $cfg
            }
            $snapshot.local=@($sample.local)
            $snapshot.state='ok'
        }elseif($sample.state -eq 'unverified'){$snapshot.state='unverified'}
    }catch{$snapshot.state='local-error'}
    if($officialFailed){$snapshot.state=if($snapshot.local.Count){'official-error'}else{'unavailable'}}
    if(Test-Path $pending){
        $old=Get-Content $pending -Raw|ConvertFrom-Json
        if($old.local){$snapshot.local=@(@($old.local)+@($snapshot.local)|Group-Object d|Sort-Object Name|Select-Object -Last 31|ForEach-Object {$_.Group[-1]})}
        $snapshot.days=@(@($old.days)+@($snapshot.days)|Group-Object d|Sort-Object Name|Select-Object -Last 90|ForEach-Object {$_.Group[-1]})
    }
    Save-Json $pending $snapshot
    $stage='pending'
    Post-Report "$($cfg.url)/v2" $cfg.key (Get-Content $pending -Raw)
    [IO.File]::Delete($pending)
    if($snapshot.state -eq 'ok'){Mark-State 'sent' 360 $snapshot.days.Count}else{Mark-State $snapshot.state 60 $snapshot.days.Count}
}catch{
    if($Mode -ne 'run'){
        if($_.Exception.Message -in 'Review SessionStart and Stop first.','Review both hooks first.','Already bound. Keep the existing enrollment.','Identity removal is pending. Retry hide when online before forgetting.'){throw}
        throw 'Operation failed. Check your sign-in, code, network and endpoint.'
    }
    if(!$stage){$stage='check-local-state'}
    Mark-State $stage 20
}finally{$lock.Dispose()}
