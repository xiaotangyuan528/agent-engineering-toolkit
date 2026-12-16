#Requires -Version 7.2
$ErrorActionPreference='Stop'
$report=Join-Path $PSScriptRoot 'report.ps1'
$folder=Join-Path $env:LOCALAPPDATA 'TeamCodexReporterToolkit'
$labels=@{
    'local-only'='仅在本机统计'; 'sent'='团队已接收'; 'bound'='已绑定，等待下次会话上报'
    'checking'='正在更新'; 'waiting-for-hooks'='请在 Codex 设置中审核两项 Hook'
    'account-changed'='账号已变化，暂停上报'; 'read-failed'='暂时无法读取用量，请检查登录状态'
    'official-error'='官方记录暂不可用'; 'binding-failed'='请核对设备绑定'
    'pending'='上报待重试'; 'unverified'='本机用量归属未核实'; 'unavailable'='暂无可用记录'
    'local-error'='本机暂估不可用'; 'check-local-state'='请检查本机状态'
}
function Show-TokenCount($n){
    if($null -eq $n){return '暂无记录'}
    return ('{0:N0}' -f $n)
}
while($true){
    Write-Host '  Codex 用量统计' -ForegroundColor Cyan
    $stateFile=Join-Path $folder 'state.json'
    if(Test-Path -LiteralPath $stateFile){
        $info=Get-Content -Raw -LiteralPath $stateFile | ConvertFrom-Json
        Write-Host "  $($labels[$info.status])    $($info.time)"
        if($info.official){
            $v=$info.official
            Write-Host "  官方用量 · $($v.date) · $($v.plan)"
            Write-Host "  当日 Token    $(Show-TokenCount $v.today)"
            Write-Host "  本月已知合计  $(Show-TokenCount $v.monthKnown)    已返回 $($v.reportedDays) 天"
            Write-Host '  日期按官方记录显示，缺失的日期不计入合计。'
        }
    }else{Write-Host '  请审核 SessionStart 和 Stop，然后新开一次 Codex 会话。'}
    if(Test-Path -LiteralPath (Join-Path $folder 'paused')){Write-Host '  当前已暂停' -ForegroundColor Yellow}
    if(Test-Path -LiteralPath (Join-Path $folder 'device.bin')){Write-Host '  已绑定团队'}else{Write-Host '  未绑定，不会向团队上报。'}
    Write-Host '  1 刷新状态    2 绑定团队    3 暂停    4 恢复'
    Write-Host '  5 开启脱敏识别    6 关闭识别    7 清除本机绑定和缓存    0 退出'
    $choice=Read-Host '选择操作'
    if($choice -eq '0'){break}
    try{
        switch($choice){
            '1' {& $report status}
            '2' {& $report bind}
            '3' {& $report pause}
            '4' {& $report resume}
            '5' {& $report identify}
            '6' {& $report hide}
            '7' {
                if((Read-Host '清除后将暂停统计，云端历史保留。确认请输入 REMOVE') -ceq 'REMOVE'){
                    & $report forget
                }
            }
        }
    }catch{Write-Host $_.Exception.Message -ForegroundColor Yellow}
}
