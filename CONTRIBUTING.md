# Contributing

## Documentation assistant

Keep the documentation assistant focused on source-grounded implementation handoffs and their review. Edit canonical skill files under skills/, then regenerate the Codex package with python scripts/build.py. Run python scripts/validate_package.py before submitting changes.

Keep the two skills independently usable. Verify source references against a fixed Git revision and distinguish source evidence from runtime results.

[Installation](INSTALL.md) · [Compatibility](COMPATIBILITY.md)

## Usage Reporter

Keep the plugin under `plugins/usage-reporter/` free of deployment URLs, real identities, secrets and live data. Keep state outside the plugin folder. Run `node --test scripts/test_usage_scanner.mjs scripts/test_usage_outbox.mjs` on Node 24. Test the hook bridge with `pwsh -NoProfile -File scripts/test_usage_reporter.ps1` on Windows. Use isolated Codex profiles for installation tests and leave hook review to the end user.

When changing the package, update its version, file list and checksum in the installer, then update the installer checksum and paths in [the installation guide](INSTALL-USAGE.md). Run `python scripts/validate_package.py` to verify the marketplace and package.
