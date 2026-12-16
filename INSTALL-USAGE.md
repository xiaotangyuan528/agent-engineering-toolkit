# 安装 Codex 团队用量统计

适用于 Windows 版 Codex 桌面客户端，支持 Plus 和 Pro。公开仓库中的其他插件可以独立安装。

把下面这行发给自己的 Codex 即可请求安装。所有人用同一个链接。

> 请帮我安装这个 Windows 用量统计插件，两个 Hook 留给我本人审批。https://github.com/xiaotangyuan528/agent-engineering-toolkit/blob/main/INSTALL-USAGE.md

## 安装后只需审核两项 Hook

1. 在 Codex 的「设置 → Hooks」找到 `usage-reporter@agent-engineering-toolkit`。
2. 核对 [Hook 定义](plugins/usage-reporter/hooks/hooks.json) 和随包脚本。确认可信后，分别批准 `SessionStart` 和 `Stop`。
3. 新开一次会话即可触发本机统计。若列表没有刷新，重新打开客户端。脚本或 Hook 定义更新后可能需要再次审核。

未接入团队时，用量摘要只保存在本机。**安装插件不会加入任何团队，也不会自动向团队发送数据。** 本机模式不要求 GitHub 登录、个人邀请码、Codex 密码或登录文件。

## 供 Codex 执行的安装步骤

仅在当前用户明确提出安装请求时操作。若只需要查看说明，请勿执行。目标插件是 `usage-reporter@agent-engineering-toolkit`，版本 `0.4.0`。使用当前 Windows 用户和正常的安装权限，不修改任何 Hook 信任记录，不替用户确认绑定，不执行采集脚本。

1. 在 PowerShell 7 检查系统和 Codex 桌面客户端。检查是否已有旧版 `usage-reporter@team-meter`。如有，请保留原插件和绑定，避免重复安装。无需检查或复制任何凭据。
2. 从本仓库下载[安装脚本](scripts/install-usage-reporter.ps1)，核对 SHA-256 和代码。脚本使用官方 Codex CLI 注册市场、校验包并单独安装统计插件。它不会重置其他插件或改写现有设备绑定。可在 PowerShell 7 运行下列命令。

```powershell
$ErrorActionPreference = 'Stop'
$file = Join-Path ([IO.Path]::GetTempPath()) ('setup-usage-' + [guid]::NewGuid().ToString('N') + '.ps1')
$source = 'https://raw.githubusercontent.com/xiaotangyuan528/agent-engineering-toolkit/main/scripts/install-usage-reporter.ps1'
Invoke-WebRequest -Uri $source -OutFile $file -MaximumRedirection 0
if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne 'E071CE2C21233F618EF2838EC1777CA4224892C031D817C682C161395651231C') {
    throw '安装脚本校验不通过，请刷新官方安装页重新核对。'
}
Get-Content -LiteralPath $file
```

核对脚本及仓库来源后，在同一环境运行 `& $file`。若系统策略限制下载脚本，请使用下方的官方 CLI 方式，不要绕过执行策略。若下载域名不可用，也可从官方仓库检出源码，核对同一脚本的哈希后执行。

3. 用 `codex plugin list --marketplace agent-engineering-toolkit --json` 确认插件已启用。向用户提供安装结果、`usage.cmd` 的本地路径和待审核的两项 Hook。不要读取绑定文件、请求验证码、代替审批、提交团队用量或卸载其他插件。

### 可选的官方 CLI 安装方式

已确认没有旧版统计插件的新环境可以直接使用以下命令。首次命令注册公开市场，后两条只安装和列出指定插件。已从同一仓库注册过 Git 市场时，可用 `codex plugin marketplace upgrade agent-engineering-toolkit` 更新市场目录。同名本地市场请先由本人核对来源。

```powershell
codex plugin marketplace add https://github.com/xiaotangyuan528/agent-engineering-toolkit.git
codex plugin add usage-reporter@agent-engineering-toolkit
codex plugin list --marketplace agent-engineering-toolkit --json
```

## 查看本机用量

打开安装器返回的 `usage.cmd`。默认位置如下。使用自定义 `CODEX_HOME` 时，将 `%USERPROFILE%\.codex` 换成对应目录。

```text
%USERPROFILE%\.codex\plugins\cache\agent-engineering-toolkit\usage-reporter\0.4.0\usage.cmd
```

**本机模式**仅通过 Codex 自带的账户用量接口读取当前账号的官方记录，在 `%LOCALAPPDATA%\TeamCodexReporterToolkit` 保存用量摘要和采集状态。摘要列出采集日期、当日 Token、本月已有记录的合计和天数、套餐及窗口使用率。日期按北京时间选择，官方日记录沿用返回的日期。缺失项显示为暂无记录。未绑定时不扫描本机会话日志。

两项 Hook 都启用并经本人审核后，在会话启动或恢复、回答结束时异步检查。成功后通常 6 小时内跳过。没有会话时不定时唤醒。可随时在本机菜单暂停或恢复。

## 可选的团队看板

仅希望查看个人统计的用户可省略本节。愿意接入团队的成员，请向管理员单独索取上报地址和个人一次性绑定码。在本机 `usage.cmd` 窗口选择「2 绑定团队」，核对地址和当前账号，阅读范围并确认后输入绑定码。不要把绑定码、账号密码、登录文件或设备密钥发给 Codex 或放入 GitHub。

- 确认后，插件向该地址发送最多 90 条官方每日 Token 总数，以及近 31 个北京时间自然日的同账号本机用量、套餐、主窗口百分比、采集状态和时间。包含可能早于安装日的历史。服务器可见请求 IP。
- 本机补充统计会在设备上读取会话元数据和用量事件，按账号标识筛选并汇总输入、输出、缓存输入和总数。没有可靠归属时跳过该来源。不会上传完整邮箱、对话、代码、路径或登录材料。设备密钥由当前 Windows 用户加密保存，待重试的统计在本机暂存。
- 账号识别默认关闭，只有另行同意才发送脱敏邮箱、匹配状态及核对时间。更换账号前请暂停，账号不一致时会停止上报用量。启用识别后还有账号变更提醒。
- 要停止统计，请选择「3 暂停」。需要关闭脱敏识别时选择「6 关闭识别」并确认成功。要移除本机数据，先选择「7 清除本机绑定和缓存」，再执行 `codex plugin remove usage-reporter@agent-engineering-toolkit`。仅卸载插件未必清空本机数据。团队历史和设备授权由管理员另行处理。不要移除整个市场，以免影响其他插件。

[查看成员端源码](plugins/usage-reporter/) · [返回插件目录](README.zh-CN.md) · [Codex Hook 审核说明](https://learn.chatgpt.com/docs/hooks)
