#Requires -Version 7.2
# Offline, synthetic account data only. Never use the normal reporter directory.
$ErrorActionPreference='Stop'
$original=$env:LOCALAPPDATA
$savedThread=$env:CODEX_THREAD_ID
$workspace=Split-Path -Parent $PSScriptRoot
$tempRoot=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())
$homeDir=Join-Path $tempRoot ("reporter-tests-"+[guid]::NewGuid().ToString('N'))
function Assert-True($condition,$desc){if(!$condition){throw "FAILED $desc"};"PASS $desc"}
try{
    $env:LOCALAPPDATA=$homeDir
    New-Item $homeDir -ItemType Directory -Force | Out-Null
    $plugin=Join-Path $workspace 'plugins\usage-reporter'
    Copy-Item -LiteralPath "$plugin\report.ps1" -Destination $homeDir
    Copy-Item -LiteralPath "$plugin\delivery.ps1" -Destination $homeDir
    $clockSource=Get-Content -Raw -LiteralPath "$plugin\cadence.ps1"
    $clockSource=$clockSource.Replace('return [DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours(8))','return $mock.clock')
    $clockSource | Set-Content -LiteralPath "$homeDir\cadence.ps1"
    # Exercise the actual encrypted grant scope, without accessing Task Scheduler.
    $lib=Get-Content -Raw -LiteralPath "$plugin\schedule.ps1"
    $lib=$lib.Substring($lib.IndexOf('function Get-MeterConsentScope'),$lib.IndexOf('function Get-MeterTaskOwner')-$lib.IndexOf('function Get-MeterConsentScope'))
    $lib+=@'
function Get-MeterBundleHash { return $mock.bundle }
function Enable-MeterSchedule([switch]$ExistingOnly) {
    if(!$mock.grant){return $false}
    Save-Secret @{v=1;seed=('e'*64);scope=(Get-MeterConsentScope);bundle=$mock.bundle} $permitFile
    [IO.File]::Delete($paused)
    return $true
}
function Disable-MeterSchedule {
    [IO.File]::WriteAllText($paused,'paused')
    [IO.File]::Delete($permitFile)
}
'@
    Set-Content -LiteralPath "$homeDir\schedule.ps1" -Value $lib
    # Freeze only this fixture's clock, so the exercise survives the 90-day TTL.
    (Get-Content -Raw -LiteralPath "$plugin\outbox.mjs").Replace('const now=Date.now()','const now=1796256005000')|Set-Content "$homeDir\outbox.mjs"
    $app="$homeDir\report.ps1"
    'console.log(JSON.stringify({state:"ok",identity:"test",local:[{d:"2026-12-01",n:30,i:25,c:15,o:5}]}))'|Set-Content "$homeDir\local.mjs"
    $data="$homeDir\TeamCodexReporterToolkit"
    # Separate independent fixture days. Retry tests keep both records intact.
    function Reset-TestSample {
        [IO.File]::Delete("$data\state.json")
        [IO.File]::Delete("$data\cadence.bin")
    }
    function Invoke-DueRetry {
        $prior=Get-Content -LiteralPath "$data\state.json" -Raw | ConvertFrom-Json
        $prior.next=0
        $prior | ConvertTo-Json -Depth 12 -Compress | Set-Content -LiteralPath "$data\state.json"
        & $app run
    }
    $previous=Join-Path $homeDir 'TeamCodexReporter'
    [void][IO.Directory]::CreateDirectory($previous)
    $oldDevice=Join-Path $previous 'device.bin'
    [IO.File]::WriteAllText($oldDevice,'test fixture')
    & $app run
    Assert-True (!(Test-Path -LiteralPath $data) -and [IO.File]::ReadAllText($oldDevice) -ceq 'test fixture') 'scheduled run leaves migration destination free'
    [IO.File]::Delete($oldDevice)
    [IO.Directory]::Delete($previous,$false)
    $collector=Get-Content -Raw -LiteralPath "$plugin\collect.ps1"
    . ([scriptblock]::Create($collector.Substring(0,$collector.IndexOf('$package = Get-AppxPackage'))))
    Assert-True ((Get-MeterPlan 'plus') -eq 'plus' -and (Get-MeterPlan 'pro') -eq 'pro' -and (Get-MeterPlan 'prolite') -eq 'pro') 'individual plans use Codex display groups'
    $rejected=$false
    try{Get-MeterPlan 'self_serve_business_prolite'}catch{$rejected=$true}
    Assert-True $rejected 'do not map business plans to individual Pro'
    $zero=@{startDate='2026-12-01';tokens=0}
    $sampleDays=@(Get-MeterDays @{dailyUsageBuckets=@($zero,$zero)})
    Assert-True ($sampleDays.Count -eq 1 -and $sampleDays[0].n -eq 0) 'same official day and zero never duplicated'
    Assert-True (@(Get-MeterDays @{dailyUsageBuckets=@()}).Count -eq 0) 'empty official response has no invented zero'
    foreach($bad in @(@{startDate='2026-12-01';tokens=4},@{startDate='2026-02-30';tokens=4},@{startDate='2026-12-02';tokens=-1})){
        $refused=$false
        try{$null=Get-MeterDays @{dailyUsageBuckets=@($zero,$bad)}}catch{$refused=$true}
        Assert-True $refused 'invalid official series cannot poison pending uploads'
    }
    function Hash-Value([string]$s){[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($s))).ToLowerInvariant()}
    $pair=@{userId='member';workspaceRouting=@{chatgptAccountId='workspace'}}
    Assert-True ((Get-MeterAccountPin $pair) -ceq (Hash-Value '["member","workspace"]')) 'Codex account/read pin matches the exact rollout header tuple'
    Assert-True (!(Get-MeterAccountPin @{userId='member'})) 'incomplete account identity cannot create a local pin'
    $sampleCollector=@'
$accountPin=$mock.pin
$email=$testMail
$plan='plus'
if($IdentityOnly){$mock.identity++;return}
'@
    # Use the production reservation step rather than simulating the decision.
    $sampleCollector+=[Environment]::NewLine+$collector.Substring($collector.IndexOf('    $readSkip=Start-MeterDailyRead'),$collector.IndexOf('    $officialFailed=$false')-$collector.IndexOf('    $readSkip=Start-MeterDailyRead'))
    $sampleCollector+=@'
$mock.reads++
if($mock.interrupted){throw 'Stop after claiming the daily read'}
$officialFailed=$false
$snapshot=@{plan='plus';p=23;t=1796256000000;days=@(@{d=$testDay;n=$sampleTokens})}
'@
    Set-Content -LiteralPath "$homeDir\collect.ps1" -Value $sampleCollector
    $sampleTokens=123

    $testMail='demo@example.invalid'
    $testDay='2026-12-01'
    $mock=@{clock=[DateTimeOffset]::Parse('2026-12-03T18:00:00+08:00');fail=$false;calls=0;reads=0;identity=0;delays=0;consent=$false;messages=@()}
    function Read-Host($Prompt,[switch]$AsSecureString){
        if($AsSecureString){return ConvertTo-SecureString ('1'*32) -AsPlainText -Force}
        if($Prompt.Contains('HISTORY') -and $mock.history){return 'HISTORY'}
        if($Prompt.Contains('YES')){if($mock.consent){return 'YES'}else{return 'NO'}}
        'https://demo.example.workers.dev'
    }
    function Invoke-RestMethod($Method,$Uri,$Headers,$ContentType,$Body,$MaximumRedirection,$TimeoutSec,[switch]$SkipHttpErrorCheck,$StatusCodeVariable,$ResponseHeadersVariable){
        if(!$Uri.StartsWith('https://demo.example.workers.dev/') -or $MaximumRedirection -ne 0){throw 'Unexpected destination'}
        if($Uri.EndsWith('/v3/capabilities')){
            Set-Variable -Scope 1 -Name $StatusCodeVariable -Value 404
            return @{ok=$false}
        }
        if($StatusCodeVariable){Set-Variable -Scope 1 -Name $StatusCodeVariable -Value 200}
        $mock.calls++
        if($mock.fail){throw 'offline'}
        $mock.messages+=@($Body)
        @{ok=$true;version=2;identity=1;replacement=$mock.replacement}
    }
    & $app
    Assert-True ($mock.reads -eq 0 -and $mock.calls -eq 0) 'no collection before review'
    & $app setup
    Assert-True ($mock.reads -eq 0 -and !(Test-Path "$data\consent.bin")) 'declining setup leaves no grant'
    $mock.grant=$true
    $mock.bundle='test-build'
    $mock.pin='test'
    & $app setup
    $mock.bundle='changed'
    & $app run
    Assert-True ($mock.reads -eq 1 -and $mock.identity -eq 0) 'modified code cannot reuse a prior grant'
    $mock.bundle='test-build'
    $current=Get-Content -Raw -LiteralPath "$data\state.json"|ConvertFrom-Json
    Assert-True ($mock.calls -eq 0 -and $mock.reads -eq 1 -and $current.status -eq 'local-only') 'no upload by default'
    Assert-True ($null -eq $current.official.today -and $current.official.monthKnown -eq 123 -and $current.official.reportedDays -eq 1) 'known month total, missing today stays null'
    $savedDay=$testDay
    $testDay=$current.official.date
    $sampleTokens=0
    Reset-TestSample
    & $app
    $current=Get-Content -Raw -LiteralPath "$data\state.json"|ConvertFrom-Json
    Assert-True ($null -ne $current.official.today -and $current.official.today -eq 0 -and $current.official.monthKnown -eq 0) 'explicit zero'
    $testDay=$savedDay
    $sampleTokens=123
    & $app bind
    Assert-True ($mock.calls -eq 0 -and !(Test-Path "$data\device.bin")) 'decline leaves local-only state'
    $mock.consent=$true
    & $app bind
    Assert-True ($mock.calls -eq 1 -and (Test-Path "$data\device.bin")) 'enroll + DPAPI'
    Reset-TestSample
    $mock.fail=$true
    & $app run
    $offline=Get-Content -Raw -LiteralPath "$data\state.json"|ConvertFrom-Json
    Assert-True ((Test-Path "$data\outbox-v1.sqlite") -and $offline.queue.count -eq 1 -and $offline.status -eq 'pending' -and $mock.calls -eq 2) 'encrypted offline buffer'
    $mock.fail=$false
    $buffer=@{t=1796255999000;days=@(@{d='2026-11-30';n=10});plan='plus';state='unverified';coverage='unverified';local=@()}
    $buffer|ConvertTo-Json -Depth 5 -Compress|Set-Content "$data\pending.json"
    $testDay='2026-12-02'
    Reset-TestSample
    & $app
    $total=$mock.calls
    Assert-True ($total -eq 5 -and ($mock.messages[-3]|ConvertFrom-Json).days[0].d -eq '2026-12-01' -and !(Test-Path "$data\pending.json")) 'unacknowledged and migrated snapshots replay separately'
    $migrated=$mock.messages[-2]|ConvertFrom-Json
    $latest=$mock.messages[-1]|ConvertFrom-Json
    Assert-True ($migrated.t -eq $buffer.t -and !$migrated.officialRead -and $latest.days[0].d -eq '2026-12-02' -and $latest.officialRead -and $latest.coverage -eq 'ok') 'retain original timestamp without fabricating observations'
    Assert-True (($mock.messages -join '') -notmatch 'demo@|binding|email|prompt|path') 'no identifier or content in request'
    & $app
    Assert-True ($mock.calls -eq $total) 'throttle'
    Reset-TestSample
    & $app pause
    & $app
    Assert-True ($mock.calls -eq $total) 'pause'
    $testMail='other@example.invalid'
    & $app resume
    & $app
    Assert-True ($mock.calls -eq $total -and (Get-Content "$data\state.json"|ConvertFrom-Json).status -eq 'account-changed') 'account switch'
    $testMail='demo@example.invalid'
    $originalScanner=Get-Content "$homeDir\local.mjs" -Raw
    foreach($quality in 'partial','empty','unverified','local-error'){
        $expectedCount=if($quality -eq 'partial'){1}else{0}
        $fixture=$originalScanner.Replace('state:"ok"','state:"'+$quality+'"')
        if(!$expectedCount){$fixture=$fixture -replace 'local:\[.*?\]','local:[]'}
        Set-Content "$homeDir\local.mjs" $fixture
        Reset-TestSample
        & $app
        $sent=$mock.messages[-1]|ConvertFrom-Json
        Assert-True ($sent.coverage -eq $quality -and $sent.local.Count -eq $expectedCount -and $sent.state -ne 'ok' -and (Get-Content "$data\state.json"|ConvertFrom-Json).status -eq $quality) "distinguish $quality"
    }
    Set-Content "$homeDir\local.mjs" $originalScanner
    $enrollment=([Net.NetworkCredential]::new('',(Get-Content -LiteralPath "$data\device.bin" -Raw|ConvertTo-SecureString)).Password)|ConvertFrom-Json
    $enrollment|Add-Member -NotePropertyName boundAt -NotePropertyValue ([DateTimeOffset]::Parse('2026-12-02T00:05:00+08:00').ToUnixTimeMilliseconds())
    $enrollment|Add-Member -NotePropertyName previousPin -NotePropertyValue ('a'*64)
    $serialized=$enrollment|ConvertTo-Json -Compress
    [IO.File]::WriteAllText("$data\device.bin",((ConvertTo-SecureString $serialized -AsPlainText -Force)|ConvertFrom-SecureString))
    $queued=@{t=1796255999000;plan='plus';days=@(@{d='2026-12-01';n=456});local=@(@{d='2026-12-01';n=88;i=80;o=8;c=2})}
    $queued|ConvertTo-Json -Depth 6|Set-Content "$data\pending.json"
    Reset-TestSample
    & $app
    $sent=$mock.messages[-1]|ConvertFrom-Json
    Assert-True ($sent.days.Count -eq 1 -and $sent.days[0].d -eq '2026-12-02' -and $sent.days[0].at -eq $sent.t -and !$sent.officialRead) 'only post-change official readings with real timestamps'
    Assert-True ($sent.local.Count -eq 0 -and $sent.coverage -eq 'empty' -and $sent.state -eq 'unverified') 'pre-change observations never overwrite local totals'
    Assert-True ($mock.messages[-1] -notmatch 'boundAt|previousPin|key|binding|email') 'account change settings stay on device'
    Set-Content "$homeDir\local.mjs" $originalScanner.Replace('2026-12-01','2026-12-02')
    Reset-TestSample
    & $app
    $sent=$mock.messages[-1]|ConvertFrom-Json
    Assert-True ($sent.local.Count -eq 1 -and $sent.local[0].n -eq 30) 'cutover date included in local totals'
    # An ambient conversation must never establish the identity for a scheduled read.
    $enrollment.PSObject.Properties.Remove('pin')
    [IO.File]::WriteAllText("$data\device.bin",((ConvertTo-SecureString ($enrollment|ConvertTo-Json -Compress) -AsPlainText -Force)|ConvertFrom-SecureString))
    $env:CODEX_THREAD_ID='old-session'
    $mock.pin='a'*64
    $beforeMismatch=$mock.reads
    $calls=$mock.calls
    Reset-TestSample
    & $app run -Scheduled
    $pendingState=Get-Content "$data\state.json" -Raw|ConvertFrom-Json
    Assert-True ($pendingState.status -eq 'unverified' -and $mock.reads -eq $beforeMismatch -and $mock.calls -eq $calls) 'old account pin blocked before official read'
    $mock.pin='test'
    Invoke-DueRetry
    $after=Get-Content -LiteralPath "$data\state.json" -Raw|ConvertFrom-Json
    Assert-True ($mock.calls -eq $calls+1 -and $after.status -eq 'sent' -and !$after.probe) 'trusted account verified without a new chat'
    Assert-True (($mock.messages[-1]|ConvertFrom-Json).coveredFrom -eq '2026-12-02' -and ($mock.messages -join '') -notmatch 'old-session|new-session|probe|previousPin') 'date scope only, never a session name or fingerprint'
    $env:CODEX_THREAD_ID='another-session'
    & $app
    Assert-True ($mock.calls -eq $calls+1) 'a successful collection retains its original cooldown'
    $env:CODEX_THREAD_ID=$savedThread
    & $app identify
    Assert-True (($mock.messages[-1]|ConvertFrom-Json).mask -eq 'de***@example.invalid') 'opt-in masking'
    Reset-TestSample
    $testMail='other@example.invalid'
    & $app
    Assert-True (($mock.messages[-1]|ConvertFrom-Json).state -eq 'changed' -and ($mock.messages -join '') -notmatch 'other@|demo@') 'alert without disclosing new account'
    & $app hide
    Assert-True (($mock.messages[-1]|ConvertFrom-Json).state -eq 'off') 'identity opt out'
    & $app forget
    Assert-True (!(Test-Path "$data\device.bin")) 'forget'
    $mock.replacement=$true
    $testMail='demo@example.invalid'
    & $app resume
    & $app bind
    $fresh=([Net.NetworkCredential]::new('',(Get-Content -LiteralPath "$data\device.bin" -Raw|ConvertTo-SecureString)).Password)|ConvertFrom-Json
    Assert-True ($fresh.boundAt -gt 0 -and !$fresh.pin) 'server-designated replacement starts without a verified session'
    & $app forget
    # Replace the two trusted origins only on this disposable, offline test copy.
    function Get-TestDigest([string]$s){
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($s))).ToLowerInvariant()
    }
    $mockPortal='https://team.example.workers.dev'
    $mockRelay='https://demo.example.workers.dev'
    $mockLink="$mockPortal/join/"+('a'*32)
    $sampleReport=(Get-Content -Raw -LiteralPath $app).Replace('bab5c075a6c488509327b1c337af52b822ebb09f3324700a3da1d28e6ed9b14c',(Get-TestDigest $mockPortal)).Replace('3227aaea42047af23d00b3addd9aff18de47d8a81e2b543ce03f4e305a1480f7',(Get-TestDigest $mockRelay))
    Set-Content -LiteralPath $app -Value $sampleReport
    $mock.decision='pending'
    $mock.destination=$mockRelay
    $mock.requests=@()
    $mock.outbound=@()
    $mock.code=200
    function Invoke-RestMethod($Method,$Uri,$Headers,$ContentType,$Body,$MaximumRedirection,$TimeoutSec,[switch]$SkipHttpErrorCheck,$StatusCodeVariable,$ResponseHeadersVariable){
        if($MaximumRedirection -ne 0 -or $Method -ne 'Post' -or $ContentType -ne 'application/json'){throw 'Unsafe request'}
        if($Uri -eq $mockLink){
            if($Headers.Origin -cne $mockPortal -or $Headers['X-Team'] -ne '1' -or $Headers.Authorization -cnotmatch '^Bearer [0-9a-f]{64}$'){throw 'Missing enrollment proof'}
            Set-Variable -Scope 1 -Name $StatusCodeVariable -Value $mock.code
            $mock.requests+=@(@{proof=$Headers.Authorization;raw=$Body;obj=($Body|ConvertFrom-Json)})
            if($mock.fail){throw 'Offline'}
            return @{state=$mock.decision;relay=$mock.destination}
        }
        Set-Variable -Scope 1 -Name $StatusCodeVariable -Value 200
        if($Uri -eq "$mockRelay/v3/capabilities"){
            return @{ok=$true;version=3;seq=0;hash=$null;epoch='a'*32;parser=1;sources=2;localOnly=$true;limit=16384;gzip=$false}
        }
        if($Uri -ne "$mockRelay/v3" -or (Get-TestDigest $Body) -cne $Headers['X-Meter-Digest']){throw 'Unexpected destination'}
        $mock.outbound+=@(@{proof=$Headers.Authorization;raw=$Body;obj=($Body|ConvertFrom-Json)})
        return @{ok=$true;version=3;epoch='a'*32;seq=1;hash=$Headers['X-Meter-Digest'];committed=$true}
    }
    function Invoke-TestEvent {
        Reset-TestSample
        & $app run
    }
    function Get-Label { (Get-Content -Raw -LiteralPath "$data\state.json"|ConvertFrom-Json).status }
    $testMail='Demo@example.invalid'
    $before=$mock.reads
    foreach($invalid in @($mockLink.Replace('team.','other.'),"$mockLink?extra=1","$mockLink/",$mockLink.Replace('https:', 'http:'))){
        $blocked=$false
        try{& $app prepare -TeamLink $invalid}catch{$blocked=$true}
        Assert-True ($blocked -and !(Test-Path "$data\team.bin")) 'reject wrong team URL'
    }
    & $app prepare -TeamLink $mockLink
    $digest=(Get-FileHash "$data\team.bin").Hash
    & $app prepare -TeamLink $mockLink
    Assert-True ($digest -eq (Get-FileHash "$data\team.bin").Hash -and $mock.requests.Count -eq 0 -and $mock.reads -eq $before) 'private configuration only, no account access or upload during setup'
    & $app run
    & $app run -Scheduled
    Assert-True ($mock.requests.Count -eq 0 -and $mock.reads -eq $before -and (Get-Label) -eq 'waiting-for-consent') 'team request requires a current grant for this installation'
    $mock.fail=$true
    & $app setup
    Assert-True ((Get-Label) -eq 'team-retry' -and $mock.outbound.Count -eq 0) 'lost response cannot trigger usage upload'
    $mock.fail=$false
    Invoke-TestEvent
    $r=$mock.requests[-1]
    Assert-True ($mock.requests.Count -eq 2 -and $r.proof -eq $mock.requests[0].proof -and $r.obj.device -eq $mock.requests[0].obj.device -and $r.obj.device -match '^[a-f0-9]{64}$') 'one proof and one device across retries'
    Assert-True ($r.obj.action -eq 'request' -and $r.obj.email -ceq 'demo@example.invalid' -and ($r.obj.psobject.Properties.Name|Sort-Object) -join ',' -eq 'action,device,email' -and $mock.reads -eq $before -and $mock.outbound.Count -eq 0 -and (Get-Label) -eq 'team-pending') 'email and device digest only, no usage or plan while pending'
    Assert-True ((Get-Content -Raw "$data\team.bin") -notmatch 'demo@|workers\.dev' -and (Get-Content -Raw "$data\state.json") -notmatch 'demo@|workers\.dev') 'local state never contains cleartext email or link'
    & $app pause
    Invoke-TestEvent
    Assert-True ($mock.requests.Count -eq 2) 'pause stops application polling'
    $testMail='other@example.invalid'
    & $app resume
    Invoke-TestEvent
    Assert-True ($mock.requests.Count -eq 2 -and (Get-Label) -eq 'account-changed') 'account switch blocks polling'
    $testMail='demo@example.invalid'
    Invoke-TestEvent
    Assert-True ($mock.requests.Count -eq 3 -and $mock.requests[-1].raw -ceq '{"action":"status"}') 'approval check omits email'
    $mock.decision='rejected'
    Invoke-TestEvent
    Invoke-TestEvent
    Assert-True ((Get-Label) -eq 'team-rejected' -and $mock.requests.Count -eq 4 -and $mock.outbound.Count -eq 0) 'no repeat after rejection'
    & $app forget
    $mock.decision='pending'
    & $app prepare -TeamLink $mockLink
    & $app setup
    & $app ungroup
    $pendingSetting=([Net.NetworkCredential]::new('',(Get-Content "$data\team.bin" -Raw|ConvertTo-SecureString)).Password)|ConvertFrom-Json
    Assert-True ($pendingSetting.noSources -eq $true) 'a member can disable grouping before team approval'
    $mock.decision='cancelled'
    & $app forget
    Assert-True ($mock.requests[-1].raw -ceq '{"action":"cancel"}' -and !(Test-Path "$data\team.bin")) 'withdraw request on forget'
    $mock.code=409
    & $app prepare -TeamLink $mockLink
    & $app setup
    Assert-True ((Get-Label) -eq 'team-conflict' -and !(Test-Path "$data\device.bin")) 'duplicate blocked'
    & $app forget
    $mock.code=200
    $mock.decision='pending'
    & $app prepare -TeamLink $mockLink
    & $app setup
    $issued=$mock.requests[-1]
    $mock.decision='approved'
    $mock.destination='https://wrong.example.workers.dev'
    Invoke-TestEvent
    Assert-True ($mock.outbound.Count -eq 0 -and !(Test-Path "$data\device.bin") -and (Get-Label) -eq 'team-retry') 'no upload to substituted relay'
    $mock.destination=$mockRelay
    $mock.consent=$false
    $scanner='console.log(JSON.stringify({state:"ok",identity:"test",local:[{d:"2026-12-02",n:30,i:25,c:15,o:5,b:[["C","C","H","R",1,25,5,15]]}]}))'
    Set-Content "$homeDir\local.mjs" $scanner
    Invoke-TestEvent
    Assert-True ((Test-Path "$data\device.bin") -and !(Test-Path "$data\team.bin") -and (Get-Label) -eq 'sent' -and $mock.outbound.Count -eq 1) 'first report follows approval automatically'
    $first=$mock.outbound[0]
    Assert-True ($first.raw -notmatch 'demo@|email|binding|proof' -and $first.obj.days.Count -eq 1 -and (Get-TestDigest ($first.proof.Substring(7))) -eq $issued.obj.device -and $first.proof -ne $issued.proof) 'separate device key matches digest and usage excludes email'
    Assert-True ($first.obj.parser -eq 2 -and $first.obj.sourceSince -lt $first.obj.groupSince -and $first.obj.local[0].b[0][1] -ceq 'C') 'full source history defaults on after one grant and team approval, with no extra menu confirmation'
    $expectedStart=([DateTimeOffset]::FromUnixTimeMilliseconds([long]$first.obj.sourceSince)).ToOffset([TimeSpan]::FromHours(8))
    Assert-True ($expectedStart.ToString('yyyy-MM-dd HH:mm') -ceq '2026-11-03 00:00') 'automatic backfill starts at Shanghai midnight, 31 calendar days inclusive'
    & $app ungroup
    # Pilot using an isolated, frozen UTC clock. Record only synthetic fields.
    $entryBefore=Get-Content "$data\device.bin" -Raw
    $mock.consent=$false
    & $app groups
    Assert-True ($entryBefore -ceq (Get-Content "$data\device.bin" -Raw)) 'declining source evidence leaves the binding byte-for-byte intact'
    $mock.consent=$true
    $pilotScript=(Get-Content -Raw -LiteralPath $app).Replace('$since=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()','$since=1796255998000')
    Set-Content -LiteralPath $app -Value $pilotScript
    & $app groups
    $mock.v3=@{seq=1;hash=(Get-TestDigest $first.raw);epoch='a'*32;simulation='rate';data=@();checks=0}
    $scanner='console.log(JSON.stringify({state:"ok",identity:"test",local:[{d:"2026-12-03",n:30,i:25,c:15,o:5,b:[["C","O","S","R",1,20,5,10]]}]}))'
    Set-Content "$homeDir\local.mjs" $scanner
    function Invoke-RestMethod($Method,$Uri,$Headers,$ContentType,$Body,$MaximumRedirection,$TimeoutSec,[switch]$SkipHttpErrorCheck,$StatusCodeVariable,$ResponseHeadersVariable){
        if($Method -ne 'Post' -or $MaximumRedirection -ne 0 -or $first.proof -cne $Headers.Authorization){throw 'Changed binding'}
        $server=$mock.v3
        Set-Variable -Scope 1 -Name $StatusCodeVariable -Value 200
        if($Uri -eq "$mockRelay/v3/capabilities"){
            $server.checks++
            $server.pilot=($Body|ConvertFrom-Json).pilot
            if($server.simulation -eq 'rate'){
                Set-Variable -Scope 1 -Name $StatusCodeVariable -Value 429
                Set-Variable -Scope 1 -Name $ResponseHeadersVariable -Value @{'Retry-After'=@('3600')}
                return @{ok=$false}
            }
            if($server.simulation -eq 'deny'){
                Set-Variable -Scope 1 -Name $StatusCodeVariable -Value 401
                return @{ok=$false}
            }
            return @{ok=$true;version=3;seq=$server.seq;hash=$server.hash;epoch=$server.epoch;parser=1;sources=2;localOnly=$true;limit=16384;gzip=$false}
        }
        if($Uri -ne "$mockRelay/v3" -or (Get-TestDigest $Body) -cne $Headers['X-Meter-Digest']){throw 'Bad body digest or destination'}
        $v=$Body|ConvertFrom-Json
        if($v.epoch -cne $server.epoch -or $v.seq -ne $server.seq+1){throw 'Bad sequence'}
        $server.data+=@($Body)
        if($server.simulation -eq 'bad'){return @{ok=$true;version=2}}
        $server.seq=$v.seq
        $server.hash=$Headers['X-Meter-Digest']
        if($server.simulation -eq 'lost'){throw 'Dropped after commit'}
        return @{ok=$true;version=3;epoch=$v.epoch;seq=$v.seq;committed=$true;hash=$server.hash}
    }
    Invoke-TestEvent
    $qstate=Get-Content "$data\state.json" -Raw|ConvertFrom-Json
    Assert-True ($mock.v3.pilot -and $qstate.queue.count -eq 1 -and $qstate.status -eq 'pending' -and $qstate.next -ge $mock.clock.AddMinutes(58).ToUnixTimeSeconds()) '429 respects Retry-After and retains staged batch'
    $readsBeforeRetry=$mock.reads
    $mock.v3.simulation='bad'
    Invoke-DueRetry
    Assert-True ((Get-Label) -eq 'bad-receipt' -and $mock.v3.seq -eq 1 -and $mock.v3.data.Count -eq 1) 'generic success cannot clear v3 queue'
    $mock.v3.simulation='lost'
    Invoke-DueRetry
    $captured=$mock.v3.data[0]|ConvertFrom-Json
    Assert-True ($mock.v3.data[1] -ceq $mock.v3.data[0] -and $captured.local[0].b[0][0] -ceq 'C' -and $captured.groupSince -eq 1796255998000 -and $captured.parser -eq 1) 'retry carries exactly the consented evidence and identical bytes'
    Assert-True (($mock.v3.data -join '') -notmatch 'email|proof|demo@|https|session|pin|binding' -and (Get-Label) -eq 'pending') 'no raw identifiers or body credentials after dropped ACK'
    $mock.v3.simulation='ok'
    Invoke-DueRetry
    Assert-True ($mock.reads -eq $readsBeforeRetry) 'backoff, receipt repair and lost ACK never query usage a second time'
    Assert-True ((Get-Label) -eq 'sent' -and $mock.v3.data.Count -eq 2 -and $mock.v3.seq -eq 2) 'committed lost receipt recovered on next event'
    $mock.v3.simulation='deny'
    $sampleTokens=117
    Invoke-TestEvent
    Assert-True ((Get-Label) -eq 'binding-rejected' -and $mock.v3.data.Count -eq 2) '401 preserves pending data and never re-enrolls'
    & $app ungroup
    $mock.v3.simulation='ok'
    Invoke-TestEvent
    Assert-True ((Get-Label) -eq 'sent' -and !$mock.v3.pilot -and $mock.v3.data.Count -gt 2 -and ($mock.v3.data[2..($mock.v3.data.Count-1)] -join '') -notmatch 'groupSince|"b"') 'disabling evidence strips pending groups and preserves enrollment'
    $entry=Get-Content "$data\device.bin" -Raw
    $mock.consent=$false
    & $app sources
    Assert-True ($entry -ceq (Get-Content "$data\device.bin" -Raw)) 'declined expansion preserves the original binding'
    $mock.history=$true
    & $app sources
    $scanner='console.log(JSON.stringify({state:"ok",identity:"test",local:[{d:"2026-12-03",n:30,i:25,c:15,o:5,b:[["C","C","H","R",1,25,5,15]]}]}))'
    Set-Content "$homeDir\local.mjs" $scanner
    Invoke-TestEvent
    $wide=$mock.v3.data[-1]|ConvertFrom-Json
    Assert-True ((Get-Label) -eq 'sent' -and $wide.parser -eq 2 -and $wide.local[0].b[0][1] -ceq 'C' -and $wide.sourceSince -lt $wide.groupSince) 'expanded historical aggregates reach the negotiated receiver'
    Assert-True ($mock.v3.data[-1] -notmatch 'email|proof|demo@|https|session|pin|binding|test') 'expanded payload excludes raw identity and gateway details'
    & $app ungroup
    # Simulate a real 0.8 DPAPI object without the new preference property.
    function Read-SampleDevice {
        $protected=Get-Content -LiteralPath "$data\device.bin" -Raw|ConvertTo-SecureString
        return [Net.NetworkCredential]::new('',$protected).Password|ConvertFrom-Json
    }
    function Save-SampleDevice($entry) {
        $str=ConvertTo-SecureString ($entry|ConvertTo-Json -Compress) -AsPlainText -Force
        [IO.File]::WriteAllText("$data\device.bin",($str|ConvertFrom-SecureString))
    }
    $oldSample=Read-SampleDevice
    $oldSample.PSObject.Properties.Remove('sourceSince')
    Save-SampleDevice $oldSample
    Set-Content "$homeDir\local.mjs" $originalScanner
    Invoke-TestEvent
    Assert-True (!$mock.v3.pilot -and ($mock.v3.data[-1]|ConvertFrom-Json).parser -eq 1) 'an explicit 0.8 opt-out remains off across upgrade'
    $oldSample.groupSince=1796250000000
    $oldSample|Add-Member -Name boundAt -Value ([long]1796255900000) -MemberType NoteProperty -Force
    Save-SampleDevice $oldSample
    Set-Content "$homeDir\local.mjs" $scanner
    $before=$mock.v3.checks
    & $app pause
    & $app run
    Assert-True ($mock.v3.checks -eq $before) 'paused upgrade stays paused'
    & $app resume
    Invoke-TestEvent
    $converted=Read-SampleDevice
    Assert-True ($converted.sourceSince -eq $oldSample.boundAt -and $converted.key -ceq $oldSample.key -and $converted.binding -ceq $oldSample.binding) 'default all-source migration preserves identity and exact account switch time'
    $sent=$mock.v3.data[-1]|ConvertFrom-Json
    Assert-True ($sent.parser -eq 2 -and $sent.sourceSince -eq $oldSample.boundAt) 'upgraded device resamples history immediately'
    $before=$mock.v3.checks
    & $app run
    Assert-True ($before -eq $mock.v3.checks) 'normal cooldown resumes after the first automatic refresh'
    function Read-TestDay {
        $encrypted=Get-Content -LiteralPath "$data\cadence.bin" -Raw|ConvertTo-SecureString
        return [Net.NetworkCredential]::new('',$encrypted).Password|ConvertFrom-Json
    }
    # A completed day's gate survives repeated launches, a restart, a lost
    # display cache and a member pause. The actual schedule is encrypted.
    $current=Read-TestDay
    $reads=$mock.reads
    $identityBefore=$mock.identity
    $delayBefore=$mock.delays
    $mock.clock=[DateTimeOffset]::Parse('2026-12-03T23:59:59+08:00')
    [IO.File]::Delete("$data\state.json")
    & $app run
    & $app pause
    & $app resume
    & $app run
    Assert-True ($reads -eq $mock.reads -and $delayBefore -eq $mock.delays -and $identityBefore -eq $mock.identity) 'reboot, duplicate launches, lost display cache and resume do not repeat a daily read'
    $slot=[DateTimeOffset]::FromUnixTimeSeconds($current.next).ToOffset([TimeSpan]::FromHours(8))
    Assert-True ($slot.Day -eq 4 -and $slot.Hour -ge 9 -and $slot.Hour -lt 16) 'next daily slot is a Beijing daytime second'
    $mock.clock=$slot.AddSeconds(-1)
    & $app run
    Assert-True ($mock.reads -eq $reads -and (Read-TestDay).next -eq $current.next) 'same device gets the same time across restarts and skips the second before it'
    $mock.clock=$slot
    & $app run
    & $app run
    Assert-True ($mock.reads -eq $reads+1) 'one new read at or after scheduled time'
    $reads=$mock.reads
    $mock.clock=[DateTimeOffset]::Parse('2026-12-07T08:00:00+08:00')
    & $app run
    $monday=Read-TestDay
    $at=[DateTimeOffset]::FromUnixTimeSeconds($monday.next).ToOffset([TimeSpan]::FromHours(8))
    Assert-True ($mock.reads -eq $reads -and $at.Day -eq 7 -and $at.Hour -ge 9 -and $at.Hour -lt 16 -and $monday.waiting) 'inactive weekend gets a fresh Monday slot, never one request per missed day'
    $mock.clock=$mock.clock.AddDays(1)
    & $app run
    & $app run
    Assert-True ($mock.reads -eq $reads+1 -and !(Read-TestDay).waiting) 'an active morning-only user catches up once on their next active day'
    $mock.clock=$mock.clock.AddDays(1).AddHours(10)
    $mock.interrupted=$true
    $reads=$mock.reads
    & $app run
    $mock.interrupted=$false
    Assert-True ((Get-Label) -eq 'read-failed' -and $mock.reads -eq $reads+1) 'claim daily read before a simulated crash'
    Invoke-DueRetry
    Assert-True ($reads+1 -eq $mock.reads) 'a failed official attempt cannot trigger a second same-day query'
    $mock.clock=$mock.clock.AddDays(-1)
    Invoke-DueRetry
    Assert-True ((Get-Label) -eq 'clock-conflict' -and $reads+1 -eq $mock.reads) 'clock rollback cannot defeat the daily gate'
    Reset-TestSample
    $mock.clock=[DateTimeOffset]::Parse('2026-12-03T08:00:00+08:00')
    $reads=$mock.reads
    & $app run
    & $app run
    Assert-True ((Read-TestDay).day -eq '2026-12-03' -and $mock.reads -eq $reads+1) 'immediate first sample before normal slot, no repeat'
    $reads=$mock.reads
    # Simulate 0.9.0 having read official usage but the chat was ineligible.
    Reset-TestSample
    $env:CODEX_THREAD_ID='verified-return'
    $mock.clock=$mock.clock.AddSeconds(2)
    @{official=@{date='2026-12-03';plan='plus';windowUsedPct=23};status='unverified';records=1;next=$mock.clock.AddMinutes(55).ToUnixTimeSeconds()}|ConvertTo-Json -Depth 5|Set-Content "$data\state.json"
    Set-Content -LiteralPath "$homeDir\local.mjs" -Value ($scanner.Replace('n:30,i:25','n:31,i:26').Replace(',25,5,15',',26,5,15'))
    $before=$mock.v3.data.Count
    & $app run
    $afterRepair=$mock.v3.data[-1]|ConvertFrom-Json
    Assert-True ($mock.reads -eq $reads -and $mock.v3.data.Count -eq $before+1 -and $afterRepair.localOnly -and $afterRepair.local[0].n -eq 31 -and !$afterRepair.checked -and !$afterRepair.days.Count -and $null -eq $afterRepair.p) '0.9.0 same-day repair attaches local evidence without a second usage or rate read'
    & $app run
    Assert-True ($mock.reads -eq $reads -and $mock.v3.data.Count -eq $before+1 -and !(Read-TestDay).repair -and (Read-TestDay).summary.windowUsedPct -eq 23) 'same-day repair is idempotent and preserves the previous official summary'
    $rebound=Read-SampleDevice
    $rebound|Add-Member -NotePropertyName previousPin -NotePropertyValue ('b'*64) -Force
    Save-SampleDevice $rebound
    $mock.clock=$mock.clock.AddSeconds(3)
    Set-Content -LiteralPath "$homeDir\local.mjs" -Value ($scanner.Replace('n:30,i:25','n:38,i:33').Replace(',25,5,15',',33,5,15'))
    $slot=(Read-TestDay).next
    $mock.bundle='rebind-upgrade'
    & $app update
    & $app run
    $estimate=$mock.v3.data[-1]|ConvertFrom-Json
    Assert-True ($mock.reads -eq $reads -and $mock.v3.data.Count -eq $before+2 -and $estimate.localOnly -and
        $estimate.local[0].n -eq 38 -and !$estimate.days.Count -and !$estimate.checked -and $null -eq $estimate.p -and
        (Read-TestDay).next -eq $slot -and (Read-TestDay).summary.windowUsedPct -eq 23) 'rebind upgrade refreshes only local numbers once and preserves the next slot'
    # Also exercise an ordinary existing binding without a previous account.
    $ordinary=Read-SampleDevice
    $ordinary.PSObject.Properties.Remove('previousPin')
    $ordinary.PSObject.Properties.Remove('boundAt')
    Save-SampleDevice $ordinary
    $mock.clock=$mock.clock.AddSeconds(1)
    $mock.bundle='ordinary-same-day'
    $before=$mock.v3.data.Count
    Set-Content -LiteralPath "$homeDir\local.mjs" -Value $scanner
    & $app setup
    & $app setup
    & $app update
    $estimate=$mock.v3.data[-1]|ConvertFrom-Json
    Assert-True ($mock.reads -eq $reads -and $mock.v3.data.Count -eq $before+1 -and $estimate.localOnly -and
        $estimate.local[0].n -eq 30 -and !$estimate.days.Count -and !$estimate.checked -and $null -eq $estimate.p -and
        (Read-TestDay).next -eq $slot -and (Read-TestDay).summary.windowUsedPct -eq 23) 'normal same-day upgrade posts once; reinstall and update of identical bytes do nothing'

    # The daily gate from an older release has no bundle marker. Restore a
    # previous-day failed local scan with a real, later scheduled slot today.
    $oldDay=Read-TestDay
    $oldDay.PSObject.Properties.Remove('reportedBundle')
    $oldDay.day='2026-12-02'
    $oldDay.next-=86400
    $oldDay.summary.date=$oldDay.day
    $oldDay.outcome='local-error'
    $dayBytes=ConvertTo-SecureString ($oldDay|ConvertTo-Json -Depth 8 -Compress) -AsPlainText -Force
    [IO.File]::WriteAllText("$data\cadence.bin",($dayBytes|ConvertFrom-SecureString))
    @{status='local-error';next=$oldDay.next;nextSample=$oldDay.next;official=$oldDay.summary}|ConvertTo-Json -Depth 5|Set-Content "$data\state.json"
    $early=$mock.clock
    $before=$mock.v3.data.Count
    $mock.bundle='ordinary-morning'
    & $app run
    Assert-True ($mock.reads -eq $reads -and $mock.v3.data.Count -eq $before) 'changed files cannot trigger a report without a new grant'
    & $app update
    $advanced=$mock.v3.data[-1]|ConvertFrom-Json
    Assert-True ($mock.reads -eq $reads+1 -and $mock.v3.data.Count -eq $before+1 -and !$advanced.localOnly -and $advanced.p -eq 23 -and
        $advanced.checked.Count -and (Read-TestDay).next -eq $slot -and (Read-TestDay).day -eq '2026-12-03') 'morning upgrade after local-error sends today immediately and preserves the next day slot'
    $reads=$mock.reads
    & $app setup
    $mock.clock=[DateTimeOffset]::FromUnixTimeSeconds($oldDay.next+900).ToOffset([timespan]::FromHours(8))
    & $app run -Scheduled
    Assert-True ($mock.reads -eq $reads -and $mock.v3.data.Count -eq $before+1) 'the scheduled run cannot repeat the early upgrade collection'
    $mock.clock=$early.AddSeconds(2)
    $mock.bundle='retry-receipt'
    $before=$mock.v3.data.Count
    $mock.v3.simulation='lost'
    Set-Content -LiteralPath "$homeDir\local.mjs" -Value 'console.log(JSON.stringify({state:"local-error",local:[]}))'
    & $app setup
    $failed=$mock.v3.data[-1]|ConvertFrom-Json
    Assert-True ((Get-Label) -eq 'pending' -and $failed.localOnly -and $failed.coverage -eq 'local-error' -and $failed.state -eq 'unverified' -and
        !$failed.local.Count -and !$failed.days.Count -and !$failed.checked -and $null -eq $failed.p) 'a failed scan reports version and coverage without a fabricated zero or window'
    $mock.v3.simulation='ok'
    & $app update
    Invoke-DueRetry
    Assert-True ((Get-Label) -eq 'local-error' -and $mock.reads -eq $reads -and $mock.v3.data.Count -eq $before+1) 'a lost upgrade ACK recovers the original packet only'
    & $app ungroup
    $mock.bundle='opt-out-upgrade'
    $mock.clock=$mock.clock.AddSeconds(1)
    $before=$mock.v3.data.Count
    & $app update
    $only=$mock.v3.data[-1]|ConvertFrom-Json
    Assert-True ($mock.reads -eq $reads -and $mock.v3.data.Count -eq $before+1 -and $only.localOnly -and $only.parser -eq 1 -and
        !$only.local.Count -and !$only.days.Count -and !$only.sourceSince -and !$only.groupSince -and !(Read-SampleDevice).sourceSince) 'an opt-out with a prior read acknowledges the upgrade without collecting categories'
    Assert-True (($mock.v3.data -join '') -notmatch 'seed|cadence|nextSample|waiting|probe|verified-return|reportedBundle|ordinary-morning') 'never transmit scheduling data or the thread probe'
    $env:CODEX_THREAD_ID=$savedThread
    $busy=[IO.File]::Open("$data\gate",'Open','ReadWrite','None')
    try{
        $before=$mock.v3.checks
        & $app run
        Assert-True ($mock.v3.checks -eq $before) 'a concurrent task exits silently'
    }finally{$busy.Dispose()}
    & $app forget
    Assert-True (!(Test-Path "$data\outbox-v1.sqlite") -and !(Test-Path "$data\cadence.bin")) 'explicit forget clears the isolated queue and schedule'
}finally{
    $env:CODEX_THREAD_ID=$savedThread
    $env:LOCALAPPDATA=$original
    if(Test-Path -LiteralPath $homeDir){
        $actual=(Resolve-Path -LiteralPath $homeDir).Path
        if($actual -ceq $homeDir -and (Split-Path $actual -Parent) -eq $tempRoot -and (Split-Path $actual -Leaf) -match '^reporter-tests-[0-9a-f]{32}$' -and
           !((Get-Item -Force -LiteralPath $actual).Attributes -band [IO.FileAttributes]::ReparsePoint) -and
           !(Get-ChildItem -LiteralPath $actual -Force -Recurse -Attributes ReparsePoint)){
            foreach($file in 'report.ps1','cadence.ps1','delivery.ps1','outbox.mjs','collect.ps1','local.mjs','TeamCodexReporterToolkit\gate','TeamCodexReporterToolkit\paused'){
                [IO.File]::Delete((Join-Path $actual $file))
            }
            if((Test-Path -LiteralPath $data) -and !(Get-ChildItem -Force -LiteralPath $data)){[IO.Directory]::Delete($data,$false)}
            if(!(Get-ChildItem -Force -LiteralPath $actual)){[IO.Directory]::Delete($actual,$false)}
        }
    }
}
