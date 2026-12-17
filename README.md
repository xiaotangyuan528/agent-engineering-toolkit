# Agent Engineering Toolkit

[中文说明](README.zh-CN.md) · [Windows 用量统计安装入口](INSTALL-USAGE.md)

Install plugins independently from the `agent-engineering-toolkit` Codex marketplace.

| Plugin | Purpose | Get started |
| --- | --- | --- |
| **Usage Reporter** | Personal token summaries in Codex for Windows. Team reporting requires separate opt-in. | [Windows installation guide](INSTALL-USAGE.md) |
| **Software Technical Docs Assistant** | Source-based handoff writing and review | [Plugin or standalone skills](INSTALL.md) |

### Usage Reporter for Windows

Send [the shared installation link](https://github.com/xiaotangyuan528/agent-engineering-toolkit/blob/main/INSTALL-USAGE.md) to Codex and ask it to install the plugin. Confirm the collection scope and the Windows scheduled task once. On unbound devices the public link keeps summaries local. Existing installations should use the verified installer's `-Uninstall` first to remove the old task and plugin while retaining enrollment. To join a team, use the owner's link. The application sends your Codex sign-in email for review. After approval, the first successful binding triggers a sample. Windows staggers later samples once a day, without chat hooks.

## Software Technical Docs Assistant

Write a source-grounded engineering handoff for maintainers, then request a separate review when needed. The Codex plugin and the standalone distribution each include two skills.

| Skill | Purpose |
| --- | --- |
| `technical-implementation-documentation` | Write one Markdown handoff from a fixed Git revision. Start with the architecture and a representative scenario, then link to detailed implementation. |
| `technical-document-review` | Check the draft against the source baseline, including diagrams, navigation, asynchronous results and failure behavior. |

See [Installation](INSTALL.md) for Codex and standalone installation.

```text
$software-technical-docs-assistant:technical-implementation-documentation
Write a handoff for <module> based on the current commit.
```

```text
$software-technical-docs-assistant:technical-document-review
Review this handoff against the same commit. Fix confirmed findings in the draft.
```

[中文说明](README.zh-CN.md) · [Compatibility](COMPATIBILITY.md)
