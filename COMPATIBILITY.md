# Compatibility

## Windows Usage Reporter

Version 0.8.0 supports Codex desktop on Windows with the bundled PowerShell 7 and Node 24 runtimes and a Plus or Pro subscription. The installer verifies the bundled Node SQLite backup API, Zstandard decoder and gzip support before upgrading. The enrollment and outbox live outside the plugin cache. Existing devices can keep using v2. The v3 trial requires a compatible server and an explicit choice by the member to send source groups. Git access to the public repository is needed for marketplace registration. See [installation and privacy](INSTALL-USAGE.md).

## Documentation assistant

| Platform | Package and DOCX | Actual Codex install | Agent Skills install |
|---|---|---|---|
| Windows | Local validation and CI | Test from a clean marketplace install | Test all and single-skill installations |
| Linux | GitHub Actions matrix | Requires a Codex environment | GitHub Actions matrix |
| macOS | GitHub Actions matrix | Requires a Codex environment | GitHub Actions matrix |

The matrix describes coverage targets. Use the workflow run and release acceptance records for actual results. Automatic selection can vary with model, context and other installed skills.
