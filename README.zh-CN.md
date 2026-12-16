# Agent Engineering Toolkit

团队共用的 Codex 插件市场。按需安装任意一个插件，两个插件互相独立。

| 插件 | 用途 | 安装 |
| --- | --- | --- |
| 团队用量统计 | Windows 版 Codex 的个人 Token 统计，可选接入团队看板 | [发给 Codex 的安装链接](INSTALL-USAGE.md) |
| 软件技术交接助手 | 基于具体版本撰写技术交接文档，按需审查 | [安装技术交接助手](INSTALL.md) |

### 安装用量统计

> 请帮我安装这个 Windows 用量统计插件，两个 Hook 留给我本人审批。https://github.com/xiaotangyuan528/agent-engineering-toolkit/blob/main/INSTALL-USAGE.md

安装后，在「设置 → Hooks」核对并审核 `SessionStart` 和 `Stop`。上述链接只配置本机统计。若要接入团队，请改用管理员提供的团队链接。选择团队安装并审核两项 Hook 后，会自动提交 Codex 登录邮箱，待管理员批准后才上报用量。查看[安装、权限、暂停和移除说明](INSTALL-USAGE.md)。

## 软件技术交接助手

基于固定 Git 提交，为接手维护的研发编写一份 Markdown。先讲用途与架构，再用一个典型场景串起流程，最后链接到关键文件、函数、异常分支和源码依据。

| Skill | 何时使用 |
| --- | --- |
| `technical-implementation-documentation` | 写技术交接稿，包含总体架构、核心场景和详细实现。 |
| `technical-document-review` | 按需专项审查，核对阅读层次、图文、源码和完成语义。 |

在 Codex 中写作时调用 `$software-technical-docs-assistant:technical-implementation-documentation`。需要审查时再调用 `$software-technical-docs-assistant:technical-document-review`。

[安装说明](INSTALL.md) · [兼容性](COMPATIBILITY.md)
