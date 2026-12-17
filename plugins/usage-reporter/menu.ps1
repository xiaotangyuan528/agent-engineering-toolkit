#Requires -Version 7.2
$ErrorActionPreference='Stop'
$report=Join-Path $PSScriptRoot 'report.ps1'
$folder=Join-Path $env:LOCALAPPDATA 'TeamCodexReporterToolkit'
$setup=Join-Path $folder 'consent.bin'
$stop=Join-Path $folder 'paused'
if(!(Test-Path -LiteralPath $setup) -and !(Test-Path -LiteralPath $stop)){
    & $report setup
}
$labels=@{
    'team-pending'='已提交登录邮箱，等待管理员审批'; 'team-retry'='申请或查询暂时失败，将自动重试'
    'team-paused'='管理员暂停了该成员'; 'team-conflict'='申请重复或队列已满，请联系管理员'
    'team-rejected'='申请未通过，已停止申请'; 'team-expired'='申请已过期，已停止申请'
    'team-revoked'='设备已停用'; 'team-cancelled'='已撤回申请'; 'team-invalid'='链接已关闭或设备已移除'
    'partial'='仅上报可核实的部分本机用量，另有记录未纳入'; 'empty'='已检查，暂未读到可用的本机日记录'
    'scheduled'='等待当天的错峰采集时间'
    'delivered'='待传记录已送达';'local-only'='仅在本机统计'; 'sent'='团队已接收'; 'bound'='已绑定，等待采集'
    'checking'='正在更新'; 'waiting-for-consent'='待本人确认，按 4 启用 Windows 定时采集'
    'account-changed'='账号已变化，暂停上报'; 'read-failed'='暂时无法读取用量，请检查登录状态'
    'official-error'='官方记录暂不可用'; 'binding-failed'='请核对设备绑定'
    'pending'='上报待重试'; 'unverified'='本机用量归属未核实'; 'unavailable'='暂无可用记录'
    'queue-review'='有隔离记录或旧版文件待核，请保留文件并联系管理员'
    'queue-full'='待传空间已满，新记录可能未保存。请先恢复联网补传'
    'queue-error'='未能写入或读取待传数据。请检查磁盘空间和文件权限'
    'runtime-error'='需要支持 SQLite 的桌面运行时，请检查 Codex 版本'
    'binding-rejected'='上报授权已被拒绝。请保留本机数据并联系管理员'
    'bad-receipt'='回执不匹配。已保留待传记录'
    'wait-relay'='服务端暂不支持待传格式。已保留记录'
    'newer-storage'='检测到较新数据格式。请恢复新版插件'
    'queue-locked'='数据与绑定不匹配。请勿清除或重绑'
    'sequence-conflict'='云端和本机进度不同。请保留本机数据'
    'device-conflict'='绑定已改变，旧记录已停止上报'
    'clock-conflict'='请核对电脑日期和时间'
    'oversize-day'='单日数据超限，请保留文件并联系管理员'
    'expired'='有超过补传期的记录，请联系管理员'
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
        if($info.status -eq 'unverified'){Write-Host '  请核对当前工作账号，未核实的本机记录不会纳入。'}
        if($info.status -eq 'local-error'){Write-Host '  请检查 Codex 桌面运行环境和会话目录是否可读。'}
        if($info.nextSample){
            $next=[DateTimeOffset]::FromUnixTimeSeconds([long]$info.nextSample).ToOffset([TimeSpan]::FromHours(8))
            Write-Host "  每日错峰采集 · 下次最早 $($next.ToString('yyyy-MM-dd HH:mm:ss'))（北京时间），Windows 计划任务另随机延迟最多 15 分钟。"
        }
        if($info.queue.count){
            $q=$info.queue
            $color=switch($q.pressure){'high'{'Red'} 'warning'{'Yellow'} default{'Gray'}}
            Write-Host "  待处理 $($q.count) 批，其中隔离 $($q.held) 批。已使用 $($q.used)% 的 16 MiB 队列" -ForegroundColor $color
            if($q.used -ge 70){Write-Host '  请尽快联网并使用已绑定账号。请勿卸载或清除绑定。' -ForegroundColor $color}
        }
        if($info.official){
            $v=$info.official
            Write-Host "  官方用量 · $($v.date) · $($v.plan)"
            Write-Host "  当日 Token    $(Show-TokenCount $v.today)"
            Write-Host "  本月已知合计  $(Show-TokenCount $v.monthKnown)    已返回 $($v.reportedDays) 天"
            Write-Host '  日期按官方记录显示，缺失的日期不计入合计。团队看板另按换绑日期筛选。'
            if($null -ne $v.windowUsedPct){Write-Host "  主窗口上次采样已用 $($v.windowUsedPct)%"}
        }
    }else{Write-Host '  暂无采集记录。按 4 可确认并启用。'}
    if(Test-Path -LiteralPath (Join-Path $folder 'paused')){Write-Host '  当前已暂停' -ForegroundColor Yellow}
    if(Test-Path -LiteralPath (Join-Path $folder 'device.bin')){
        Write-Host '  已绑定团队 · 团队默认上报每日来源分组，选 1 可核对状态，选 9 可关闭'
    }elseif(Test-Path -LiteralPath (Join-Path $folder 'team.bin')){
        Write-Host '  已选团队安装。本人确认定时采集后提交登录邮箱，审批通过前不上传用量。默认补算全来源，选 9 可提前关闭。'
    }else{Write-Host '  未绑定，仅保存在本机。'}
    Write-Host '  1 查看状态或检查审批    2 手动绑定（旧方式）    3 暂停并移除任务    4 启用或恢复'
    Write-Host '  5 开启脱敏识别    6 关闭识别    7 撤回申请或清除本机绑定和缓存'
    Write-Host '  8 重新开启全来源或补传    9 关闭来源分组    0 退出'
    $choice=Read-Host '选择操作'
    if($choice -eq '0'){break}
    try{
        switch($choice){
            '1' {if(Test-Path -LiteralPath (Join-Path $folder 'team.bin')){& $report check}; & $report status}
            '2' {& $report bind; if(Test-Path -LiteralPath (Join-Path $folder 'device.bin')){& $report check}}
            '3' {& $report pause}
            '4' {& $report resume}
            '5' {& $report identify}
            '6' {& $report hide}
            '8' {& $report sources}
            '9' {& $report ungroup}
            '7' {
                if((Read-Host '待审申请将撤回，未上传的记录也会永久删除，清除后将暂停统计，已批准的设备授权和云端历史保留。确认请输入 REMOVE') -ceq 'REMOVE'){
                    & $report forget
                }
            }
        }
    }catch{Write-Host $_.Exception.Message -ForegroundColor Yellow}
}
