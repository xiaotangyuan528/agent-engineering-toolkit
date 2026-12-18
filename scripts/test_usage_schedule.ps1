#Requires -Version 7.2
# Offline. Construct a real definition in memory, without registering it.
# All scheduler mutations below are replaced with a private test double.
$ErrorActionPreference='Stop'
$plugin=(Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\plugins\usage-reporter')).ProviderPath
$version=(Get-Content -LiteralPath (Join-Path $plugin '.codex-plugin\plugin.json') -Raw|ConvertFrom-Json).version
$top=[IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())
$testRoot=Join-Path $top ("meter-schedule-"+[guid]::NewGuid().ToString('N'))
$homeDir=Join-Path $testRoot "file's 工作目录"
$cache=Join-Path $homeDir "plugins\cache\agent-engineering-toolkit\usage-reporter\$version"
$dir=Join-Path $testRoot 'TeamCodexReporterToolkit'
$paused=Join-Path $dir 'paused'
$permitFile=Join-Path $dir 'consent.bin'
$cadenceFile=Join-Path $dir 'cadence.bin'
$device=Join-Path $dir 'device.bin'
$join=Join-Path $dir 'team.bin'
function Assert-Result($ok,[string]$label){if(!$ok){throw "FAILED $label"};Write-Output "PASS $label"}
function Hash-Value([string]$s){[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($s))).ToLowerInvariant()}
function New-TeamSecret {return ('a'*64)}
function Save-Secret($record,$file){
    $secure=ConvertTo-SecureString ($record|ConvertTo-Json -Compress) -AsPlainText -Force
    [IO.File]::WriteAllText($file,($secure|ConvertFrom-SecureString))
}
function Get-SecretFile($file){[Net.NetworkCredential]::new('',(Get-Content -LiteralPath $file -Raw|ConvertTo-SecureString)).Password|ConvertFrom-Json}
function Test-TeamRelay([string]$relay){return $relay -ceq 'fixture'}
function Get-TeamOrigin {return 'mock'}
$before=$env:CODEX_HOME
try{
    if(Test-Path -LiteralPath $testRoot){throw 'Unexpected fixture collision'}
    [void][IO.Directory]::CreateDirectory($cache)
    [void][IO.Directory]::CreateDirectory($dir)
    Get-ChildItem -LiteralPath $plugin -Force|ForEach-Object {Copy-Item -LiteralPath $_.FullName -Destination $cache -Recurse}
    $env:CODEX_HOME=$homeDir
    . "$cache\cadence.ps1"
    . "$cache\schedule.ps1"
    $who=Get-MeterTaskOwner
    $def=New-MeterTaskDefinition $who ('a'*64)
    $daily=$def.Triggers[0]
    $logon=$def.Triggers[1]
    $arg=$def.Actions[0].Arguments
    Assert-Result ($def.Triggers.Count -eq 2 -and $daily.DaysInterval -eq 1 -and $daily.RandomDelay -ceq 'PT15M' -and $logon.Delay -match '^PT\d+S$' -and $logon.UserId -eq $who.sid) 'one daily trigger plus a delayed user logon fallback'
    $at=[DateTimeOffset]::Parse($daily.StartBoundary).ToUnixTimeSeconds()
    Assert-Result ($at -eq (Get-MeterSlot ('a'*64) (Get-MeterDay (Get-MeterClock)))) 'Windows trigger matches the Beijing daily gate exactly'
    Assert-Result ([string]$def.Principal.RunLevel -eq 'Limited' -and [string]$def.Principal.LogonType -eq 'Interactive' -and !$def.Settings.Hidden -and !$def.Settings.WakeToRun -and $def.Settings.StartWhenAvailable -and [string]$def.Settings.MultipleInstances -eq 'IgnoreNew' -and !$def.Settings.DisallowStartIfOnBatteries -and !$def.Settings.StopIfGoingOnBatteries) 'visible standard user, no credentials, no wake, battery and missed starts allowed'
    Assert-Result ($def.Actions.Count -eq 1 -and $arg -notmatch 'Bypass|EncodedCommand|https:|password|auth.json' -and $arg -ceq ('//B //NoLogo //E:JScript "'+$cache+'\background.js"') -and $def.Actions[0].Execute -ieq (Join-Path $env:SystemRoot 'System32\wscript.exe')) 'task holds only a runtime resolver and a local path'
    # Instrument only the disposable dispatcher. The test parent does not hide any console.
    $dispatch=Join-Path $cache 'dispatch.ps1'
    $original=[IO.File]::ReadAllText($dispatch)
    $check=@'
Add-Type -Name ConsoleTest -Namespace MeterTest -MemberDefinition @"
[System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern System.IntPtr GetConsoleWindow();
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr window);
"@
if([MeterTest.ConsoleTest]::IsWindowVisible([MeterTest.ConsoleTest]::GetConsoleWindow())){exit 45}
'@
    [IO.File]::WriteAllText($dispatch,$original.Replace('$env:CODEX_HOME=$homeDir',$check+[char]10+'$env:CODEX_HOME=$homeDir'))
    $info=[Diagnostics.ProcessStartInfo]::new($def.Actions[0].Execute,$arg)
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$false
    $info.RedirectStandardError=$true
    $info.Environment['LOCALAPPDATA']=$testRoot
    $info.Environment['CODEX_HOME']='X:\not-the-approved-home'
    $info.Arguments=$arg+' --check'
    $probe=[Diagnostics.Process]::Start($info)
    if(!$probe.WaitForExit(30000)){$probe.Kill($true);throw 'Probe timeout'}
    Assert-Result ($probe.ExitCode -eq 23 -and !(Test-Path "$dir\state.json")) 'preflight returns the child exit code without launching the reporter'
    $probe.Dispose()
    $info.Arguments=$arg
    $process=[Diagnostics.Process]::Start($info)
    if(!$process.WaitForExit(30000)){$process.Kill($true);throw 'Launcher timeout'}
    if($process.ExitCode){throw "Launcher failed: $($process.StandardError.ReadToEnd())"}
    $process.Dispose()
    [IO.File]::WriteAllText($dispatch,$original)
    Assert-Result ((Get-Content "$dir\state.json" -Raw|ConvertFrom-Json).status -eq 'waiting-for-consent' -and !(Test-Path -LiteralPath $cadenceFile)) 'no visible console, real Windows launcher resolves Codex PowerShell with Unicode and quotes, no reads without consent'
    $lib=Get-Content -LiteralPath "$cache\schedule.ps1" -Raw
    $lib=$lib.Replace('Get-ScheduledTask ','Get-SyntheticMeterTask ').Replace('Register-ScheduledTask ','Register-SyntheticMeterTask ').Replace('Set-ScheduledTask ','Set-SyntheticMeterTask ').Replace('Unregister-ScheduledTask ','Unregister-SyntheticMeterTask ')
    if($lib -match '(?:Get|Set|Register|Unregister)-ScheduledTask\b'){throw 'Unmocked scheduler access'}
    $lib=$lib.Replace('$PSScriptRoot','$cache')
    . ([scriptblock]::Create($lib))
    $mock=@{added=0;updated=0;removed=0;existing=$null}
    function Get-SyntheticMeterTask($TaskPath,$ErrorAction){if($mock.existing){$mock.existing}}
    function Register-SyntheticMeterTask($TaskName,$TaskPath,$InputObject,$ErrorAction){
        if($mock.existing -or $TaskName -cne $who.name -or $TaskPath -ne '\'){throw 'Wrong registration'}
        $mock.added++
        $mock.existing=[pscustomobject]@{TaskName=$TaskName;Actions=$InputObject.Actions;Triggers=$InputObject.Triggers
            Settings=$InputObject.Settings;Description=$InputObject.Description;Principal=$InputObject.Principal}
    }
    function Set-SyntheticMeterTask($TaskName,$TaskPath,$Action,$Trigger,$Settings,$Principal,$ErrorAction){
        if(!$mock.existing -or $TaskName -ne $who.name -or $TaskPath -ne '\'){throw 'Wrong replacement'}
        $mock.updated++
        if($Settings){$mock.existing.Settings=$Settings}
        $mock.existing.Actions=$Action
        if($Trigger){$mock.existing.Triggers=$Trigger}
    }
    function Unregister-SyntheticMeterTask($InputObject,[switch]$Confirm,$ErrorAction){
        if($InputObject.Description -cne $who.description){throw 'Wrong object'}
        $mock.removed++
        $mock.existing=$null
    }
    Assert-Result (!$mock.added -and !(Get-MeterPermit) -and $lib -notmatch 'MessageBox|Read-Host|Confirm-MeterSchedule') 'no UI prompt, no activation before the install action'
    Assert-Result ((Enable-MeterSchedule) -and $mock.added -eq 1 -and (Get-MeterPermit)) 'team installation enables one matching task'
    Assert-Result (!(Enable-MeterSchedule) -and !$mock.updated) 'same build reinstall is idempotent'
    $env:CODEX_HOME=$testRoot
    Assert-Result (!(Get-MeterPermit)) 'profile swap invalidates consent'
    $env:CODEX_HOME=$homeDir
    Save-Secret @{key='test-key';link='fixture'} $join
    Assert-Result (!(Get-MeterPermit)) 'local-only permission cannot authorize team installation'
    Assert-Result ((Enable-MeterSchedule) -and $mock.updated -eq 1 -and (Get-MeterPermit)) 'team approval updates the same owned task'
    Save-Secret @{key='test-key';url='fixture'} $device
    [IO.File]::Delete($join)
    Assert-Result ([bool](Get-MeterPermit)) 'approved application keeps the same member grant'
    Save-Secret @{key='test-key';url='different'} $device
    Assert-Result (!(Get-MeterPermit)) 'a substituted destination cannot reuse consent'
    Save-Secret @{key='test-key';url='fixture'} $device
    [IO.File]::AppendAllText("$cache\menu.ps1"," ")
    Assert-Result (!(Get-MeterPermit)) 'changed package cannot reuse an existing grant'
    $oldTriggers=$mock.existing.Triggers
    $originalAction=$mock.existing.Actions[0]
    $originalAction.Arguments+=' --check'
    $blocked=$false
    try{Enable-MeterSchedule -ExistingOnly}catch{$blocked=$true}
    Assert-Result ($blocked -and $mock.updated -eq 1) 'a modified background action is never replaced'
    $priorPath=(Join-Path (Split-Path -Parent $cache) '0.10.3\dispatch.ps1').Replace("'","''")
    $oldArgs=@'
-NoProfile -NonInteractive -Command "$p=Get-AppxPackage 'OpenAI.CodexPrimaryRuntime*' | Sort-Object Version -Descending | ForEach-Object { Join-Path $_.InstallLocation 'dependencies\native\powershell\pwsh.exe' } | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1; if(!$p){exit 2}; & $p -NoProfile -NonInteractive -File 'ENTRYPOINT'; exit $LASTEXITCODE"
'@
    $mock.existing.Actions=@([pscustomobject]@{Execute=(Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe');Arguments=$oldArgs.Replace('ENTRYPOINT',$priorPath)})
    $old=$mock.existing.Actions[0]
    $old.Arguments+=' extra'
    $blocked=$false
    try{Enable-MeterSchedule -ExistingOnly}catch{$blocked=$true}
    Assert-Result ($blocked -and $mock.updated -eq 1) 'a modified legacy action is never replaced'
    $old.Arguments=$oldArgs.Replace('ENTRYPOINT',$priorPath)
    Assert-Result ((Enable-MeterSchedule -ExistingOnly) -and $mock.added -eq 1 -and $mock.updated -eq 2 -and
        $mock.existing.Actions[0].Arguments -ceq $arg -and [object]::ReferenceEquals($oldTriggers,$mock.existing.Triggers) -and (Get-MeterPermit)) 'an in-place update replaces only the old action and keeps its triggers'
    $mock.existing.Description='other owner'
    $blocked=$false
    try{Disable-MeterSchedule}catch{$blocked=$true}
    Assert-Result ($blocked -and !$mock.removed -and (Test-Path -LiteralPath $paused) -and !(Get-MeterPermit)) 'conflicting task stays untouched and local permission is still revoked'
    $mock.existing.Description=$who.description
    Disable-MeterSchedule
    Assert-Result ($mock.removed -eq 1 -and !$mock.existing) 'pause removes only this user and this reporter task'
    $blocked=$false
    try{Enable-MeterSchedule -ExistingOnly}catch{$blocked=$true}
    Assert-Result ($blocked -and !$mock.existing -and $mock.added -eq 1) 'an in-place update never creates a schedule'
}finally{
    $env:CODEX_HOME=$before
    if(Test-Path -LiteralPath $testRoot){
        $actual=(Resolve-Path -LiteralPath $testRoot).ProviderPath
        if($actual -ine $testRoot -or [IO.Path]::GetDirectoryName($actual) -ine $top -or
            [IO.Path]::GetFileName($actual) -cnotmatch '^meter-schedule-[a-f0-9]{32}$' -or
            ((Get-Item -LiteralPath $actual -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            @(Get-ChildItem -LiteralPath $actual -Recurse -Force -Attributes ReparsePoint).Count){throw 'Review the fixture path'}
        Remove-Item -LiteralPath $actual -Recurse -Force
    }
}
