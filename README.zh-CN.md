# Agent Engineering Toolkit

团队共用的 Codex 插件市场。按需安装任意一个插件，两个插件互相独立。

| 插件 | 用途 | 安装 |
| --- | --- | --- |
| 团队用量统计 | Windows 版 Codex 的个人 Token 统计，可选接入团队看板 | [发给 Codex 的安装链接](INSTALL-USAGE.md) |
| 软件技术交接助手 | 基于具体版本撰写技术交接文档，按需审查 | [安装技术交接助手](INSTALL.md) |

### 安装用量统计

> 请帮我安装这个 Windows 用量统计插件供本机使用。https://github.com/xiaotangyuan528/agent-engineering-toolkit/blob/main/INSTALL-USAGE.md

接入团队时，把管理员复制的整段安装指令发给 Codex。安装器会保留原绑定，移除旧插件与对应任务，默认启用 Windows 每日统计。未绑定成员用登录邮箱申请。管理员批准后，首次绑定时采一次，以后每天错峰。无需审核 Hook 或新开对话。上面的公开链接仅供本机安装。查看[安装、权限、暂停和移除说明](INSTALL-USAGE.md)。

## 软件技术交接助手

基于固定 Git 提交，为接手维护的研发编写一份 Markdown。先讲用途与架构，再用一个典型场景串起流程，最后链接到关键文件、函数、异常分支和源码依据。

| Skill | 何时使用 |
| --- | --- |
| `technical-implementation-documentation` | 写技术交接稿，包含总体架构、核心场景和详细实现。 |
| `technical-document-review` | 按需专项审查，核对阅读层次、图文、源码和完成语义。 |

在 Codex 中写作时调用 `$software-technical-docs-assistant:technical-implementation-documentation`。需要审查时再调用 `$software-technical-docs-assistant:technical-document-review`。

[安装说明](INSTALL.md) · [兼容性](COMPATIBILITY.md)
