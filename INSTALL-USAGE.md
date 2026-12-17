# 安装 Codex 团队用量统计

适用于 Windows 版 Codex 桌面客户端，支持 Plus 和 Pro。公开仓库中的其他插件可以独立安装。

**接入团队**时，使用管理员在看板复制的团队安装链接。请先阅读链接里的说明，愿意参加时把该链接发给 Codex，请它安装团队版。所有成员共用同一个链接，无需单独领取绑定码。

**只想在本机统计**时，把下面这行发给自己的 Codex。

> 请帮我安装这个 Windows 用量统计插件，两个 Hook 留给我本人审批。https://github.com/xiaotangyuan528/agent-engineering-toolkit/blob/main/INSTALL-USAGE.md

## 安装后只需审核两项 Hook

1. 在 Codex 的「设置 → Hooks」找到 `usage-reporter@agent-engineering-toolkit`。
2. 核对 [Hook 定义](plugins/usage-reporter/hooks/hooks.json) 和随包脚本。确认可信后，分别批准 `SessionStart` 和 `Stop`。
3. 在已加载插件的会话完成一次对话，或新开一次会话。若列表没有刷新，重新打开客户端。脚本或 Hook 定义更新后可能需要再次审核。

**团队模式**会在两项 Hook 均启用并获批后自动提交完整的 Codex 登录邮箱和随机设备凭据的摘要。超级管理员会看到待审邮箱。请用工作账号完成申请和首次上报，安装前阅读团队链接中的显示名和邮箱保留说明。等待审批时不上传套餐或用量。批准后的下一次会话事件会自动绑定并开始上报。拒绝或过期后停止申请。接入统计不授予查看看板的权限。

**普通公开安装**不配置团队，本机摘要不会自动发给团队。已有设备绑定和通过团队链接配置的申请会保留。无需提供账号密码、登录文件或 GitHub 登录信息。

## 供 Codex 执行的本机安装步骤

收到专用团队链接时请遵循该链接的说明，先说明收集范围和目的地，且仅在本人选择团队安装时使用链接。请勿自行推测或替换团队地址。仅在当前用户明确提出安装请求时操作。若只需要查看说明，请勿执行。目标插件是 `usage-reporter@agent-engineering-toolkit`，版本 `0.7.0`。使用当前 Windows 用户和正常的安装权限，不修改任何 Hook 信任记录，不替用户确认绑定，不执行采集脚本。

1. 在 PowerShell 7 检查系统和 Codex 桌面客户端。检查是否已有旧版 `usage-reporter@team-meter`。如有，先确认本人是否要求迁移，按下方「旧版迁移」操作。无需检查或复制任何凭据。
2. 从本仓库下载[安装脚本](scripts/install-usage-reporter.ps1)，核对 SHA-256 和代码。脚本使用官方 Codex CLI 注册市场、校验包并单独安装统计插件。它不会重置其他插件或改写现有设备绑定。可在 PowerShell 7 运行下列命令。

```powershell
$ErrorActionPreference = 'Stop'
$file = Join-Path ([IO.Path]::GetTempPath()) ('setup-usage-' + [guid]::NewGuid().ToString('N') + '.ps1')
$source = 'https://raw.githubusercontent.com/xiaotangyuan528/agent-engineering-toolkit/main/scripts/install-usage-reporter.ps1'
Invoke-WebRequest -Uri $source -OutFile $file -MaximumRedirection 0
if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne 'D0CFFC833176486F7BB927D411475A052DBB826100712AC40BBC522FDC3BEAEE') {
    throw '安装脚本校验不通过，请刷新官方安装页重新核对。'
}
Get-Content -LiteralPath $file
```

核对脚本及仓库来源后，在同一环境运行 `& $file`。若系统策略限制下载脚本，请使用下方的官方 CLI 方式，不要绕过执行策略。若下载域名不可用，也可从官方仓库检出源码，核对同一脚本的哈希后执行。

3. 用 `codex plugin list --marketplace agent-engineering-toolkit --json` 确认插件已启用。向用户提供安装结果、`usage.cmd` 的本地路径和待审核的两项 Hook。不要读取绑定文件、请求验证码、代替审批、提交团队用量或卸载其他插件。

### 旧版迁移

已经安装 `usage-reporter@agent-engineering-toolkit` 的成员可直接使用原团队链接升级。请勿卸载或清除绑定。

只有原先使用 `usage-reporter@team-meter` 且本人明确要求迁移时，才在同一台电脑、同一 Windows 用户下，核对上方安装脚本后运行 `& $file -MigrateLegacy`。不要先运行旧版卸载程序。安装器会校验新版，再移除原统计插件及其专用市场，将原设备绑定、待传数据和暂停设置一并迁移。无需重新申请。若两个数据目录同时存在、原插件已停用或目录里有未知文件，请停止并核对，勿自行覆盖。迁移后请本人审核新版的两项 Hook，并用工作账号新建对话。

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
%USERPROFILE%\.codex\plugins\cache\agent-engineering-toolkit\usage-reporter\0.7.0\usage.cmd
```

**本机模式**仅通过 Codex 自带的账户用量接口读取当前账号的官方记录，在 `%LOCALAPPDATA%\TeamCodexReporterToolkit` 保存用量摘要和采集状态。摘要列出采集日期、当日 Token、本月已有记录的合计和天数、套餐及窗口使用率。日期按北京时间选择，官方日记录沿用返回的日期。缺失项显示为暂无记录。未绑定时不扫描本机会话日志。

套餐标识 `prolite` 按 Codex 的显示名归类为 Pro。管理员为原成员更换账号并设置换绑时间后，新账号只补报换绑日及之后的日值，换绑日按北京时间计算。请在换绑后新开会话确认账号归属。

两项 Hook 都启用并经本人审核后，在会话启动或恢复、回答结束时异步检查。成功统计后通常 6 小时内跳过。待审时仅在后续会话事件查询结果，最短间隔 15 秒。没有会话时不定时唤醒。可随时在本机菜单暂停或恢复。

## 团队统计的覆盖范围

已绑定设备会读取当前用户的活动和归档会话，支持普通 JSONL 和 Zstandard 压缩文件。会话需要具备可验证的用户、工作区和服务来源。按响应标识去重，计入尚未被其他记录覆盖的压缩响应。旧版日志按可验证增量计算。输入已含缓存，输出已含推理子项。

- “部分覆盖”表示本次有会话、事件或文件无法可靠计入。看板仍可显示已核实的自动暂估。
- “本机暂无记录”表示读到了符合条件的会话，当前没有可用日值。没有足够证据确认来源时显示“归属待核实”。
- 按接口日期保留官方值，缺失时使用可用暂估。采样时间只能说明客户端何时看到了记录。断网重传会保留首次读取该条数据的时间。旧版中转可能只显示“归属待核实”。

## 可选的团队看板

使用团队链接时，安装器会校验目标站点、插件文件和版本，把申请配置加密保存在当前用户的 Windows 配置中。安装器不读取账号。首次自动申请以触发时登录的 Codex 邮箱为准，请确认使用了正确的账号。待审申请有效期为 7 天，管理员处理后不再在审批列表中展示邮箱。邮箱由客户端申报，系统未验证收件权。0.4.0、0.5.0、0.5.1 和 0.6.0 可以通过同一市场升级。原绑定、暂停状态和待传队列会保留。已绑定设备再次使用团队链接时只升级插件，不会重复申请或改绑。已停用的插件需本人先确认是否启用。

**团队显示名和邮箱**　启用自动命名的团队会在审批时默认采用工作邮箱前缀作为显示名。获准查看对应用量的人能在看板和报表中看到显示名。如需使用代号，请在审批前告知管理员。审批后清除申请中的完整邮箱。通过后保留接入时的脱敏邮箱，供超级管理员和成员管理员核对，直至换绑或撤销设备。结合显示名和域名可能推知完整邮箱。具体范围以安装前的团队链接说明为准。

个人一次性绑定码仍可供需要旧方式的团队使用。在本机 `usage.cmd` 窗口选择「2 手动绑定」，核对地址和当前账号、确认后输入管理员提供的绑定码。此方式不提交登录邮箱。请勿把个人绑定码、密码、登录文件或设备密钥发给 Codex 或放入 GitHub。

- 团队审批通过或手动绑定后，插件向团队上报服务发送最多 90 条官方每日 Token 总数，以及近 31 个北京时间自然日的同账号本机用量、套餐、主窗口百分比、采集状态和时间。包含可能早于安装日的历史。服务器可见请求 IP。
- 本机补充统计会在设备上读取会话元数据和用量事件，按账号标识筛选并汇总输入、输出、缓存输入和总数。没有可靠归属时跳过该来源。用量上报不包含完整邮箱、对话、代码、路径或登录材料。设备密钥由当前 Windows 用户加密保存，待重试的统计在本机暂存。
- 日常账号核对需要另行开启，默认关闭。关闭后停止发送核对信息，接入审批时已保存的脱敏邮箱仍由团队按上述规则管理。
- 工作和个人账号请使用不同对话。登录邮箱不同会跳过用量上报，切回工作账号后，下一次符合间隔的会话事件会补报可取得的历史。跨账号续用旧对话时，本机暂估可能按会话创建账号归属。
- 要停止统计，请选择「3 暂停」。需要关闭脱敏识别时选择「6 关闭识别」并确认成功。要移除本机数据，先选择「7 撤回申请或清除本机绑定和缓存」，再执行 `codex plugin remove usage-reporter@agent-engineering-toolkit`。如需撤回待审申请，请联网操作并确认成功。仅卸载插件未必清空本机数据。团队历史和设备授权由管理员另行处理。不要移除整个市场，以免影响其他插件。

[查看成员端源码](plugins/usage-reporter/) · [返回插件目录](README.zh-CN.md) · [Codex Hook 审核说明](https://learn.chatgpt.com/docs/hooks)
