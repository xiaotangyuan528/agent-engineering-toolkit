$ErrorActionPreference = 'Stop'
# Codex protocol KnownPlan::ProLite has the display name "Pro". Keep the
# raw plan for the second read so an account or tier switch still aborts.
function Get-MeterPlan([string]$PlanType) {
    switch -CaseSensitive ($PlanType) {
        'plus' { return 'plus' }
        'pro' { return 'pro' }
        'prolite' { return 'pro' }
        default { throw 'Unsupported account' }
    }
}
function Get-MeterDays($Usage) {
    if ($null -eq $Usage.dailyUsageBuckets) { throw 'No official response' }
    $days = @{}
    foreach ($item in $Usage.dailyUsageBuckets) {
        $d = $item.startDate
        $n = $item.tokens
        $parsed = [datetime]::MinValue
        if ($d -isnot [string] -or $d -cnotmatch '^20\d\d-\d\d-\d\d$' -or
            ![datetime]::TryParseExact($d,'yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$parsed) -or
            ($n -isnot [long] -and $n -isnot [int]) -or $n -lt 0 -or $n -gt 9007199254740991L -or
            ($days.ContainsKey($d) -and $days[$d] -ne $n)) { throw 'Invalid or conflicting official record' }
        $days[$d] = $n
    }
    foreach ($d in ($days.Keys | Sort-Object | Select-Object -Last 90)) { @{d=$d;n=$days[$d]} }
}
# The same tuple is used by account-scoped rollout headers. Never persist raw IDs.
function Get-MeterAccountPin($result){
    $userId=$result.userId
    $accountId=$result.workspaceRouting.chatgptAccountId
    if($userId -isnot [string] -or $accountId -isnot [string] -or
       [string]::IsNullOrWhiteSpace($userId) -or [string]::IsNullOrWhiteSpace($accountId)){return ''}
    return Hash-Value (ConvertTo-Json -InputObject @($userId,$accountId) -Compress)
}
$package = Get-AppxPackage -Name OpenAI.Codex | Select-Object -First 1
if (!$package) { throw 'Codex desktop package not found' }
$process = New-Object System.Diagnostics.Process
$info = $process.StartInfo
$info.FileName = Join-Path $package.InstallLocation 'app\resources\codex.exe'
$info.Arguments = 'app-server'
$info.UseShellExecute = $false
$info.CreateNoWindow = $true
$info.RedirectStandardInput = $true
$info.RedirectStandardOutput = $true
$info.RedirectStandardError = $true
function Invoke-CodexRead($number, $method, $parameters) {
    $request = @{method=$method; params=$parameters; id=$number}
    $process.StandardInput.WriteLine(($request | ConvertTo-Json -Compress -Depth 6))
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.ElapsedMilliseconds -lt 25000) {
        $line = $process.StandardOutput.ReadLineAsync()
        if (!$line.Wait([int][Math]::Max(1,25000-$timer.ElapsedMilliseconds))) { break }
        if ($null -eq $line.Result) { throw 'Codex app-server exited' }
        $reply = $line.Result | ConvertFrom-Json
        if ($reply.id -ne $number) { continue }
        if ($reply.error) { throw "$method failed (code $($reply.error.code))" }
        return $reply.result
    }
    throw "$method timed out"
}
try {
    $started = $process.Start()
    $process.BeginErrorReadLine()
    $null = Invoke-CodexRead 1 initialize @{clientInfo=@{name='team_usage_reporter';version='0.10.4'};capabilities=@{experimentalApi=$true}}
    $process.StandardInput.WriteLine('{"method":"initialized"}')
    $account = Invoke-CodexRead 2 'account/read' @{refreshToken=$false}
    if (!$account.account) { throw 'Sign in to Codex first' }

    $accountPin=Get-MeterAccountPin $account
    $rawPlan = $account.account.planType
    $plan = Get-MeterPlan $rawPlan
    $email = $account.account.email
    if (!$email) {throw 'Unsupported account'}
    if ($IdentityOnly) { return }
    $readSkip=Start-MeterDailyRead $email $accountPin -Upgrade:$upgradeSample
    if ($readSkip) { return }
    $officialFailed=$false
    try {
        $usage = Invoke-CodexRead 3 'account/usage/read' @{}
        $days = @(Get-MeterDays $usage)
    } catch { $days=@();$officialFailed=$true }
    $pct=$null
    try {
        # A call crossing local midnight must not start a second day's quota read.
        if ((Get-MeterDay (Get-MeterClock)) -ne $cadence.day) { throw 'Day changed' }
        $number=(Invoke-CodexRead 4 'account/rateLimits/read' @{}).rateLimits.primary.usedPercent
        if(($number -is [int] -or $number -is [long]) -and $number -ge 0 -and $number -le 100){$pct=$number}
    } catch {}
    $again=Invoke-CodexRead 5 'account/read' @{refreshToken=$false}
    if ($again.account.email -ne $email -or $again.account.planType -cne $rawPlan -or
        (Get-MeterAccountPin $again) -cne $accountPin) {throw 'Account changed'}
    $snapshot=@{days=$days;plan=$plan;p=$pct;t=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()}
} finally {
    if ($started -and !$process.HasExited) {
        $process.StandardInput.Close()
        if (!$process.WaitForExit(3000)) { $process.Kill() }
    }
    $process.Dispose()
}
