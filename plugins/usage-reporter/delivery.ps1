# Queue operations run inside the same cross-version gate as enrollment.
# The derived key is sent on stdin, never as an argument or in an HTTP body.
function Invoke-MeterQueue($binding,[hashtable]$operation){
    if(!$script:meterNode){$script:meterNode=Get-MeterRuntime}
    if(!$script:meterNode){$script:stage='runtime-error';throw 'Runtime unavailable'}
    $operation.consent=[long]$binding.groupSince
    $operation.scope=[long]$binding.sourceSince
    $operation.secret=Hash-Value "$($binding.key)|meter/outbox/v1"
    try{
        $inputJson=ConvertTo-Json -InputObject $operation -Depth 20 -Compress
        $raw=$inputJson | & $script:meterNode "$PSScriptRoot\outbox.mjs" 2>$null
        if($LASTEXITCODE -or !$raw){$script:stage='runtime-error';throw 'Queue runtime error'}
        $result=ConvertFrom-Json -InputObject ($raw -join '') -Depth 24
    }finally{$operation.Remove('secret')}
    if(!$result.ok){
        $script:stage=if($result.error -in 'newer-storage','queue-locked','queue-full','sequence-conflict','device-conflict','wait-relay','clock-conflict','expired','oversize-day','bad-receipt','invalid-queue'){$result.error}else{'queue-error'}
        throw 'Queue action refused'
    }
    if($result.stats){$script:queueInfo=$result.stats}
    return $result
}
function Get-MeterStaging {
    Get-ChildItem -LiteralPath $dir -File | Where-Object Name -Match '^(?:staging|sources)-.+\.bin$'
}
function Save-MeterSnapshot($binding,$sample){
    # A power loss between collecting and opening SQLite leaves a sealed file.
    $files=@(Get-MeterStaging)
    if($files.Count -ge 20){$script:stage='queue-full';throw 'Staging directory full'}
    # Old clients must never import a broader total as an ungrouped estimate.
    $prefix=if($sample.sourceSince){'sources-'}else{'staging-'}
    $slot=Join-Path $dir ($prefix+[guid]::NewGuid().ToString('N')+'.bin')
    Save-Secret @{binding=$binding.binding;sample=$sample} $slot
}
function Import-MeterSnapshots($binding){
    $script:stage='queue-error'
    $cut=[long]$binding.boundAt
    if(Test-Path -LiteralPath $pending){
        $legacyHash=(Get-FileHash -LiteralPath $pending).Hash
        try{
            $earlier=Get-Content -Raw -LiteralPath $pending | ConvertFrom-Json -Depth 16
            $import=Invoke-MeterQueue $binding @{action='enqueue';sample=$earlier;legacy=$true;cutover=$cut}
            if(!$import.stored -or (Get-FileHash -LiteralPath $pending).Hash -cne $legacyHash){throw 'Queue changed'}
            # Migration is idempotent. Only the protected queue remains after commit.
            [IO.File]::Delete($pending)
        }catch{
            if($script:stage -notin 'queue-error','invalid-queue'){throw}
            $script:legacyIssue=$true
        }
    }
    foreach($file in @(Get-MeterStaging | Sort-Object CreationTimeUtc,Name)){
        if($file.Name -cnotmatch '^(?:staging|sources)-[a-f0-9]{32}\.bin$' -or $file.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Unexpected staging file'}
        $slot=Get-SecretFile $file.FullName
        if($slot.binding -cne $binding.binding){$script:stage='device-conflict';throw 'Changed binding'}
        $added=Invoke-MeterQueue $binding @{action='enqueue';sample=$slot.sample;cutover=$cut}
        if(!$added.stored){throw 'Queue not durable'}
        [IO.File]::Delete($file.FullName)
    }
}
function Request-MeterReport($binding,$path,$payload,$digest='',[switch]$Gzip){
    $httpCode=0;$responseHeaders=$null
    $headers=@{Authorization="Bearer $($binding.key)"}
    if($digest){$headers['X-Meter-Digest']=$digest}
    if($Gzip){
        $headers['Content-Encoding']='gzip'
        $payload=[Convert]::FromBase64String($payload)
    }
    $result=Invoke-RestMethod -Method Post -Uri "$($binding.url)/$path" -Body $payload -ContentType 'application/json' -Headers $headers -TimeoutSec 10 -MaximumRedirection 0 -SkipHttpErrorCheck -StatusCodeVariable httpCode -ResponseHeadersVariable responseHeaders
    if($httpCode -in 401,403){$script:stage='binding-rejected';throw 'Authorization required'}
    if($httpCode -eq 429 -or $httpCode -ge 500){
        if($responseHeaders -and $responseHeaders['Retry-After']){
            $delay=([string](@($responseHeaders['Retry-After'])[0])).Trim()
            $when=[DateTimeOffset]::MinValue
            if($delay -match '^\d{1,7}$'){$script:retryAfter=[math]::Min(1440,[Math]::Ceiling(([double]$delay)/60))}
            elseif([DateTimeOffset]::TryParse($delay,[ref]$when)){$script:retryAfter=[Math]::Min(1440,[Math]::Max(0,($when-[DateTimeOffset]::UtcNow).TotalMinutes))}
        }
        throw 'Service busy'
    }
    return @{code=[int]$httpCode;result=$result}
}
function Send-MeterQueue($binding){
    $script:stage='pending'
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $request=@{v=3;pilot=[bool]$binding.groupSince}|ConvertTo-Json -Compress
    $response=Request-MeterReport $binding 'v3/capabilities' $request
    if($response.code -eq 200 -and $response.result.version -eq 3 -and $response.result.ok){
        $cap=$response.result
    }elseif(($response.code -eq 200 -and $response.result.ok -and $response.result.version -eq 2) -or $response.code -in 400,404,405){
        $cap=@{version=2}
    }else{$script:stage='wait-relay';throw 'Unknown reporting protocol'}
    for($i=0;$i -lt 6 -and $clock.Elapsed.TotalSeconds -lt 35;$i++){
        if(Test-Path -LiteralPath $paused){return}
        $next=Invoke-MeterQueue $binding @{action='next';cap=$cap}
        if($next.empty){return}
        $m=$next.message
        if($next.recover){$ack=$next.recover}
        else{
            $path=if($m.version -eq 3){'v3'}else{'v2'}
            $response=Request-MeterReport $binding $path $m.body $m.hash -Gzip:$m.gzip
            if($response.code -eq 415 -and $m.gzip){$cap.gzip=$false;continue}
            if($response.code -eq 409 -and $response.result.error -ceq 'resync' -and $m.version -eq 3){
                $null=Invoke-MeterQueue $binding @{action='resync';d=$response.result.d;hash=$m.hash;seq=$m.seq}
                continue
            }
            if($response.code -eq 413 -and $m.version -eq 3){
                $null=Invoke-MeterQueue $binding @{action='split';hash=$m.hash;seq=$m.seq}
                continue
            }
            if($response.code -eq 400 -and $m.version -eq 3){
                # A permanent schema error must not discard a batch.
                $null=Invoke-MeterQueue $binding @{action='hold';reason='invalid';hash=$m.hash;seq=$m.seq}
                continue
            }
            if($response.code -eq 409){$script:stage='sequence-conflict';throw 'Check reporter version'}
            if($response.code -ne 200){throw 'Report not accepted'}
            $ack=$response.result
        }
        $accepted=Invoke-MeterQueue $binding @{action='ack';ack=$ack;hash=$m.hash}
        $script:confirmedDelivery=$true
        if($ack.version -eq 3){$cap.seq=$ack.seq;$cap.hash=$ack.hash}
        if($accepted.stats.count -eq $accepted.stats.held){return}
    }
}
