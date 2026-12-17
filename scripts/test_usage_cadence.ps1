#Requires -Version 7.2
# Pure calendar test. No profile, background task, account or service access.
$ErrorActionPreference='Stop'
$root=Join-Path $PSScriptRoot '..\plugins\usage-reporter'
. (Join-Path $root 'cadence.ps1')
function Hash-Value([string]$s){
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($s))).ToLowerInvariant()
}
$start=[DateTimeOffset]::Parse('2027-07-01T00:00:00+08:00')
$hours=[long[]]::new(7)
$longest=0
$maxQuarter=0
$sameSecond=0
$seeds=@(foreach($id in 1..40){Hash-Value "fixture-$id"})
for($n=0;$n -lt 365;$n++){
    $day=$start.AddDays($n)
    $name=Get-MeterDay $day
    $seen=[Collections.Generic.HashSet[long]]::new()
    $quarters=[int[]]::new(28)
    foreach($seed in $seeds){
        $at=Get-MeterSlot $seed $name
        if($at -ne (Get-MeterSlot $seed $name)){throw 'Unstable device slot'}
        # Windows adds up to PT15M to the fixed daily trigger. Use reproducible synthetic jitter.
        $jitter=[Convert]::ToUInt32((Hash-Value "fixture-delay/$seed/$name").Substring(0,8),16) % 901
        $at+=$jitter
        $seconds=$at-$day.ToUnixTimeSeconds()-9*3600
        if($seconds -lt 0 -or $seconds -ge 25200){throw 'Daily slot outside Beijing working hours'}
        if(!$seen.Add($at)){$sameSecond++}
        $hours[[int][Math]::Floor($seconds/3600)]++
        $quarters[[int][Math]::Floor($seconds/900)]++
    }
    $maximum=($quarters|Measure-Object -Maximum).Maximum
    $maxQuarter=[Math]::Max($maxQuarter,[int]$maximum)
    $longest=[Math]::Max($longest,40-$seen.Count)
}
if($longest -gt 3 -or $maxQuarter -gt 12 -or @($hours|Where-Object {$_ -eq 0}).Count -or
   @($seeds|ForEach-Object {Get-MeterSlot $_ '2027-01-01'}|Sort-Object -Unique).Count -lt 38){
    throw 'Synthetic slots are concentrated'
}
$check=[DateTimeOffset]::Parse('2028-02-28T16:00:00Z')
if((Get-MeterDay $check) -cne '2028-02-29' -or (Get-MeterDay $check.AddSeconds(-1)) -cne '2028-02-28'){throw 'Beijing midnight failed'}
$record=@{seed=$seeds[0]}
Set-MeterAttempt $record '2028-02-28'
if($record.next -ne (Get-MeterSlot $record.seed '2028-02-29')){throw 'Leap day failed'}
Set-MeterAttempt $record '2027-12-31'
if($record.next -ne (Get-MeterSlot $record.seed '2028-01-01')){throw 'Year boundary failed'}
Write-Output 'PASS 40 synthetic devices x 365 days with simulated task jitter, leap day, UTC conversion and year boundary'
[pscustomobject]@{slots=14600;hourly=$hours;peakDevicesInOne15MinSlot=$maxQuarter;sharedSecond=$sameSecond}|ConvertTo-Json -Compress
