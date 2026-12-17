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
    $null = Invoke-CodexRead 1 initialize @{clientInfo=@{name='team_usage_reporter';version='0.9.1'};capabilities=@{experimentalApi=$true}}
    $process.StandardInput.WriteLine('{"method":"initialized"}')
    # Each hook runs independently. Wait for both decisions before accessing usage.
    $listed = Invoke-CodexRead 6 'hooks/list' @{}
    $hooks = @($listed.data[0].hooks | Where-Object { $_.pluginId -ceq 'usage-reporter@agent-engineering-toolkit' })
    $approvedHooks = $hooks.Count -eq 2 -and
        @($hooks | Where-Object { !$_.enabled -or $_.trustStatus -cne 'trusted' }).Count -eq 0 -and
        $hooks.eventName -ccontains 'sessionStart' -and $hooks.eventName -ccontains 'stop'
    if (!$approvedHooks) { return }
    $account = Invoke-CodexRead 2 'account/read' @{refreshToken=$false}
    if (!$account.account) { throw 'Sign in to Codex first' }

    $rawPlan = $account.account.planType
    $plan = Get-MeterPlan $rawPlan
    $email = $account.account.email
    if (!$email) {throw 'Unsupported account'}
    if ($IdentityOnly) { return }
    $readSkip=Start-MeterDailyRead $email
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
    $again=(Invoke-CodexRead 5 'account/read' @{refreshToken=$false}).account
    if ($again.email -ne $email -or $again.planType -cne $rawPlan) {throw 'Account changed'}
    $snapshot=@{days=$days;plan=$plan;p=$pct;t=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()}
} finally {
    if ($started -and !$process.HasExited) {
        $process.StandardInput.Close()
        if (!$process.WaitForExit(3000)) { $process.Kill() }
    }
    $process.Dispose()
}
