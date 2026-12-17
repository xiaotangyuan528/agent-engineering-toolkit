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
    $null = Invoke-CodexRead 1 initialize @{clientInfo=@{name='team_usage_reporter';version='0.7.0'};capabilities=@{experimentalApi=$true}}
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
    $officialFailed=$false
    try{$usage = Invoke-CodexRead 3 'account/usage/read' @{}}catch{$usage=$null;$officialFailed=$true}
    $days = @($usage.dailyUsageBuckets | Where-Object { $_.startDate -and $null -ne $_.tokens } | Sort-Object startDate | Select-Object -Last 90 | ForEach-Object { @{d=$_.startDate;n=$_.tokens} })
    if ($null -eq $usage.dailyUsageBuckets) {$officialFailed=$true}
    $pct=$null
    try { $pct=(Invoke-CodexRead 4 'account/rateLimits/read' @{}).rateLimits.primary.usedPercent } catch {}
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
