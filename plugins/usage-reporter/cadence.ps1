# Daily accounting and delivery retries are independent. Only the gated reporter
# writes this DPAPI record. The random seed and planned times never leave Windows.
function Get-MeterClock {
    return [DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours(8))
}
function Get-MeterDay([DateTimeOffset]$when){
    return $when.ToOffset([TimeSpan]::FromHours(8)).ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
}
function Get-MeterSlot([string]$seed,[string]$day){
    $base=[DateTimeOffset]::ParseExact($day+'T09:00:00+08:00',"yyyy-MM-dd'T'HH:mm:sszzz",[Globalization.CultureInfo]::InvariantCulture)
    # Stable for this device/day across restarts. Pick a new second each day.
    $value=[Convert]::ToUInt32((Hash-Value "daily-v1/$seed/$day").Substring(0,8),16)
    return $base.ToUnixTimeSeconds()+($value % 25200)
}
function Set-MeterAttempt($record,[string]$day){
    $tomorrow=[DateTime]::ParseExact($day,'yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture).AddDays(1)
    $record.day=$day
    $record.waiting=$false
    $record.next=Get-MeterSlot $record.seed $tomorrow.ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
}
function Read-MeterCadence($prior,$binding){
    if(Test-Path -LiteralPath $cadenceFile){
        $record=Get-SecretFile $cadenceFile
        if($record.v -ne 1 -or $record.seed -cnotmatch '^[a-f0-9]{64}$' -or ($record.day -and $record.day -cnotmatch '^20\d\d-\d\d-\d\d$')){
            throw 'Check the sampling schedule'
        }
        $planned=Get-MeterDay ([DateTimeOffset]::FromUnixTimeSeconds([long]$record.next))
        if($planned -cle $record.day -or $record.next -ne (Get-MeterSlot $record.seed $planned)){throw 'Check the next sampling time'}
        return $record
    }
    $record=[pscustomobject]@{v=1;seed=(New-TeamSecret);day='';next=[long]0;outcome='';summary=$null;count=0;repair=$false;waiting=$false}
    $record.next=Get-MeterSlot $record.seed (Get-MeterDay (Get-MeterClock))
    # A 0.9.0 installation may have read the official account today, but a
    # resumed chat belonged to a retired account. Recover verified local groups
    # only. Never repeat the official read just because the package changed.
    if($prior.official.date -cmatch '^20\d\d-\d\d-\d\d$'){
        Set-MeterAttempt $record $prior.official.date
        $record.summary=$prior.official
        $record.count=[int]$prior.records
        $record.outcome=if($prior.status -in 'sent','partial','empty','unverified','local-error','official-error','unavailable','local-only'){$prior.status}else{'delivered'}
        if($binding -and (Test-TeamRelay $binding.url) -and
           ((Test-DefaultSourceScope $binding) -or ($prior.status -eq 'unverified' -and $binding.sourceSince))){
            $record.repair=$true
        }
    }
    Save-Secret $record $cadenceFile
    return $record
}
function Update-MeterWindow($record,[DateTimeOffset]$when){
    $today=Get-MeterDay $when
    if($record.day -cge $today){return}
    $planned=Get-MeterDay ([DateTimeOffset]::FromUnixTimeSeconds([long]$record.next))
    # Inactive days (weekends, travel) do not create a Monday morning backlog.
    # If there actually was activity before an unused slot, honor it next time
    # so someone who only works in the morning cannot be starved indefinitely.
    $changed=$false
    if($planned -clt $today -and !$record.waiting){
        $record.next=Get-MeterSlot $record.seed $today
        $changed=$true
    }
    if($record.next -gt $when.ToUnixTimeSeconds() -and !$record.waiting){
        $record.waiting=$true
        $changed=$true
    }
    return $changed
}
function Test-MeterDue($record,[DateTimeOffset]$when){
    $today=Get-MeterDay $when
    if($record.day -cgt $today){$script:stage='clock-conflict';throw 'Check the computer date'}
    return $record.day -clt $today -and $when.ToUnixTimeSeconds() -ge [long]$record.next
}
function Wait-MeterStagger {
    # Async hook only. Spread simultaneous launches without a resident process.
    Start-Sleep -Milliseconds ([Security.Cryptography.RandomNumberGenerator]::GetInt32(15001))
}
function Start-MeterDailyRead([string]$address){
    # Called only after collect.ps1 verified both hooks and the signed-in account.
    if($cfg -and (Hash-Value "$($cfg.key)|$($address.ToLowerInvariant())") -cne $cfg.binding){return 'account-changed'}
    if($cfg -and (Test-MeterForeignThread $cfg $thread)){return 'unverified'}
    if(Test-Path -LiteralPath $paused){return 'paused'}
    $nowAt=Get-MeterClock
    if(!(Test-MeterDue $cadence $nowAt)){return 'not-due'}
    # Reserve before the first usage RPC, even if it times out or the process
    # dies. Subsequent hooks may deliver sealed data, never repeat this read.
    Set-MeterAttempt $cadence (Get-MeterDay $nowAt)
    $cadence.outcome='read-failed'
    $cadence.repair=$false
    $cadence.summary=$null
    $cadence.count=0
    Save-Secret $cadence $cadenceFile
    return $null
}
function Set-MeterOutcome([string]$label,$info,[int]$count){
    $cadence.outcome=$label
    $cadence.count=$count
    $cadence.summary=$info
    $cadence.repair=$false
    Save-Secret $cadence $cadenceFile
}
function Finish-MeterDelivery {
    $summary=$cadence.summary
    if($script:legacyIssue -or $script:queueInfo.held){Mark-State 'queue-review' 60 $cadence.count;return}
    if($script:queueInfo.count){Mark-State 'pending' 2 $cadence.count;return}
    $label=if($cadence.outcome){$cadence.outcome}else{'delivered'}
    Mark-State $label 0 $cadence.count -Daily
}
