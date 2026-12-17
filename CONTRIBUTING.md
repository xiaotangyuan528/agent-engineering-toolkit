# Contributing

## Documentation assistant

Keep the documentation assistant focused on source-grounded implementation handoffs and their review. Edit canonical skill files under skills/, then regenerate the Codex package with python scripts/build.py. Run python scripts/validate_package.py before submitting changes.

Keep the two skills independently usable. Verify source references against a fixed Git revision and distinguish source evidence from runtime results.

[Installation](INSTALL.md) · [Compatibility](COMPATIBILITY.md)

## Usage Reporter

Keep the plugin under `plugins/usage-reporter/` free of deployment URLs, real identities, secrets and live data. Keep state outside the plugin folder. Run `node --test scripts/test_usage_scanner.mjs scripts/test_usage_outbox.mjs` on Node 24. On Windows, run `pwsh -NoProfile -File scripts/test_usage_reporter.ps1`, `scripts/test_usage_cadence.ps1` and `scripts/test_usage_schedule.ps1` in PowerShell 7. Keep installation tests in isolated Codex profiles with `-InstallOnly`. Exercise task definitions in memory and mock scheduler writes. Only an explicit team installation request enables daily reporting.

When changing the package, update its version, file list and checksum in the installer, then update the installer checksum and paths in [the installation guide](INSTALL-USAGE.md). Run `python scripts/validate_package.py` to verify the marketplace and package.
