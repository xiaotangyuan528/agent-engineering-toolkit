#Requires -Version 7.2
# Offline, synthetic account data only. Never use the normal reporter directory.
$ErrorActionPreference='Stop'
$original=$env:LOCALAPPDATA
$workspace=Split-Path -Parent $PSScriptRoot
$tempRoot=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())
$homeDir=Join-Path $tempRoot ("reporter-tests-"+[guid]::NewGuid().ToString('N'))
function Assert-True($condition,$desc){if(!$condition){throw "FAILED $desc"};"PASS $desc"}
try{
    $env:LOCALAPPDATA=$homeDir
    New-Item $homeDir -ItemType Directory -Force | Out-Null
    $plugin=Join-Path $workspace 'plugins\usage-reporter'
    Copy-Item -LiteralPath "$plugin\report.ps1" -Destination $homeDir
    $app="$homeDir\report.ps1"
    'console.log(JSON.stringify({state:"ok",identity:"test",local:[]}))'|Set-Content "$homeDir\local.mjs"
    $data="$homeDir\TeamCodexReporterToolkit"
    $collector=Get-Content -Raw -LiteralPath "$plugin\collect.ps1"
    $guard=$collector.Substring($collector.IndexOf('    $hooks = '),$collector.IndexOf('    $account = ')-$collector.IndexOf('    $hooks = '))
    $sampleCollector=@'
$listed=@{data=@(@{hooks=$probeHooks})}
'@
    $sampleCollector+=[Environment]::NewLine+$guard
    $sampleCollector+=@'
$mock.reads++
$officialFailed=$false
$email=$testMail
$plan='plus'
$snapshot=@{plan='plus';p=23;t=1796256000000;days=@(@{d=$testDay;n=$sampleTokens})}
'@
    Set-Content -LiteralPath "$homeDir\collect.ps1" -Value $sampleCollector
    $sampleTokens=123
    $probeHooks=@(
        @{pluginId='usage-reporter@agent-engineering-toolkit';enabled=$true;eventName='sessionStart';trustStatus='untrusted'}
        @{pluginId='usage-reporter@agent-engineering-toolkit';enabled=$true;eventName='stop';trustStatus='untrusted'}
    )
    $testMail='demo@example.invalid'
    $testDay='2026-12-01'
    $mock=@{fail=$false;calls=0;reads=0;consent=$false;messages=@()}
    function Read-Host($Prompt,[switch]$AsSecureString){
        if($AsSecureString){return ConvertTo-SecureString ('1'*32) -AsPlainText -Force}
        if($Prompt.Contains('YES')){if($mock.consent){return 'YES'}else{return 'NO'}}
        'https://demo.example.workers.dev'
    }
    function Invoke-RestMethod($Method,$Uri,$Headers,$ContentType,$Body,$MaximumRedirection,$TimeoutSec){
        if(!$Uri.StartsWith('https://demo.example.workers.dev/') -or $MaximumRedirection -ne 0){throw 'Unexpected destination'}
        $mock.calls++
        if($mock.fail){throw 'offline'}
        $mock.messages+=@($Body)
        @{ok=$true;version=2;identity=1}
    }
    & $app
    Assert-True ($mock.reads -eq 0 -and $mock.calls -eq 0) 'no collection before review'
    $probeHooks[0].trustStatus='trusted'
    & $app
    Assert-True ($mock.reads -eq 0) 'one approval is insufficient'
    $probeHooks[1].trustStatus='trusted'
    $probeHooks[1].enabled=$false
    & $app
    Assert-True ($mock.reads -eq 0) 'disabled hook blocks collection'
    $probeHooks[1].enabled=$true
    & $app
    $current=Get-Content -Raw -LiteralPath "$data\state.json"|ConvertFrom-Json
    Assert-True ($mock.calls -eq 0 -and $mock.reads -eq 1 -and $current.status -eq 'local-only') 'no upload by default'
    Assert-True ($null -eq $current.official.today -and $current.official.monthKnown -eq 123 -and $current.official.reportedDays -eq 1) 'known month total, missing today stays null'
    $savedDay=$testDay
    $testDay=$current.official.date
    $sampleTokens=0
    [IO.File]::Delete("$data\state.json")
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
    $mock.fail=$true
    & $app
    Assert-True ((Test-Path "$data\pending.json") -and $mock.calls -eq 2) 'offline buffer'
    $mock.fail=$false
    $testDay='2026-12-02'
    [IO.File]::Delete("$data\state.json")
    & $app
    Assert-True ($mock.calls -eq 3 -and ($mock.messages[-1]|ConvertFrom-Json).days.Count -eq 2 -and !(Test-Path "$data\pending.json")) 'merge and retry'
    Assert-True (($mock.messages -join '') -notmatch 'demo@|binding|email|prompt|path') 'no identifier or content in request'
    & $app
    Assert-True ($mock.calls -eq 3) 'throttle'
    [IO.File]::Delete("$data\state.json")
    & $app pause
    & $app
    Assert-True ($mock.calls -eq 3) 'pause'
    & $app resume
    $testMail='other@example.invalid'
    & $app
    Assert-True ($mock.calls -eq 3 -and (Get-Content "$data\state.json"|ConvertFrom-Json).status -eq 'account-changed') 'account switch'
    $testMail='demo@example.invalid'
    & $app identify
    Assert-True (($mock.messages[-1]|ConvertFrom-Json).mask -eq 'de***@example.invalid') 'opt-in masking'
    [IO.File]::Delete("$data\state.json")
    $testMail='other@example.invalid'
    & $app
    Assert-True (($mock.messages[-1]|ConvertFrom-Json).state -eq 'changed' -and ($mock.messages -join '') -notmatch 'other@|demo@') 'alert without disclosing new account'
    & $app hide
    Assert-True (($mock.messages[-1]|ConvertFrom-Json).state -eq 'off') 'identity opt out'
    & $app forget
    Assert-True (!(Test-Path "$data\device.bin")) 'forget'
}finally{
    $env:LOCALAPPDATA=$original
    if(Test-Path -LiteralPath $homeDir){
        $actual=(Resolve-Path -LiteralPath $homeDir).Path
        if($actual -ceq $homeDir -and (Split-Path $actual -Parent) -eq $tempRoot -and (Split-Path $actual -Leaf) -match '^reporter-tests-[0-9a-f]{32}$' -and
           !((Get-Item -Force -LiteralPath $actual).Attributes -band [IO.FileAttributes]::ReparsePoint) -and
           !(Get-ChildItem -LiteralPath $actual -Force -Recurse -Attributes ReparsePoint)){
            foreach($file in 'report.ps1','collect.ps1','local.mjs','TeamCodexReporterToolkit\gate','TeamCodexReporterToolkit\paused'){
                [IO.File]::Delete((Join-Path $actual $file))
            }
            if((Test-Path -LiteralPath $data) -and !(Get-ChildItem -Force -LiteralPath $data)){[IO.Directory]::Delete($data,$false)}
            if(!(Get-ChildItem -Force -LiteralPath $actual)){[IO.Directory]::Delete($actual,$false)}
        }
    }
}
