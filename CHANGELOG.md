# Changelog

## Usage Reporter 0.10.4

- Run daily and logon checks without a console or menu. The visible Windows task still runs as the current user and can be paused from `usage.cmd`.
- Check startup before replacing a running team installation. Recognize the previous PowerShell action during upgrades and reject unrelated actions.

## Usage Reporter 0.10.3

- On a team upgrade, send the first report immediately. If today's official read is still due, run it early and keep tomorrow's slot. Otherwise send only eligible local summaries or a version receipt when grouping is disabled.
- Keep the encrypted queue and respect pauses and retry delays. Reinstalling identical code does not trigger another collection. The installer distinguishes a cloud receipt from local installation.

## Usage Reporter 0.10.2

- Estimate new usage in conversations started under the previous binding. Count only requests after the rebind and inside the enabled source window. A return to the old account in the same conversation can overestimate usage.
- Keep the current account check, source categories and daily limit. Refresh the local estimate once on a rebind upgrade without querying official usage again. Use `-KeepSchedule` to update only an existing task's plugin path.

## Usage Reporter 0.10.1

- Treat a member’s explicit team installation request as the action to enable daily Windows reporting. Remove the extra plugin dialog. Keep paused members paused.
- Check the replacement first, preserve state, retire the previous plugin and task, then install the current version in one command. Public installation on an unbound device stays local.

## Usage Reporter 0.10.0

- Remove both chat hooks. Ask the member to confirm a visible, limited Windows task once. Pause revokes the permission and removes that task.
- Sample on first binding and once a day thereafter, with a per-device slot and daily jitter. Reboots, late logins and retries share the encrypted day marker.
- Match local log headers to the signed-in account and workspace without an active thread. Preserve the enrollment, queue, daily read and source preferences across removal and reinstallation.
- `-Uninstall` revokes this installation’s permission and removes only its verified task and plugin. Other plugins and team data are retained.

## Usage Reporter 0.8.0

- Keep existing team approval, enrollment, pause and identity preferences. Verify the package and make a Windows user-protected recovery snapshot before upgrading.
- Persist encrypted pending snapshots outside the plugin cache. Preserve historical observations across restarts and migrate the old buffer once. Report held batches and capacity warnings in the local menu.
- Negotiate v3 during the pilot. Submit whole-day changes, verify committed receipts, reuse the same bytes after an upgrade and honor server backoff. Continue using v2 on nonparticipating devices.
- Add optional source evidence for verified usage after a separate local consent. The default is off. Use menu 8 to enable and 9 to disable it.
- Both asynchronous hooks still require review by the member. No background scheduler or executable code downloads were added.

## Usage Reporter 0.7.1

- Keep the v2 daily reporting contract. Server-side changes to totals or quota displays do not require a plugin update.
- Retry the first unverified replacement binding on a different chat without changing normal upload or offline retry intervals. Keep the session fingerprint local.
- Deduplicate identical official days and isolate conflicting responses. Preserve valid quota snapshots even without an official day.
- Locate the desktop Node runtime from non-bundled shells. Keep existing enrollment and pause state on upgrades from 0.7.0.

## Usage Reporter 0.7.0

- Support ProLite accounts under the Pro display name. Check the underlying plan again before reporting.
- Protect earlier daily totals when a member changes accounts. Require a new conversation to establish the replacement identity and deduplicate long responses.
- Preserve enrollment, pause state and pending uploads on upgrades from 0.6.0. Allow an explicit migration from the earlier team-meter installation without a second application.
- Check the requested marketplace independently of other plugin catalogs. Review both hooks after installation.

## Usage Reporter 0.6.0

- Read Zstandard archives, reconcile per-response records with token counters, and exclude inherited requests in child threads.
- Preserve the original observation time on offline retries. Distinguish incomplete coverage, empty results and unverified ownership.
- Support upgrades from 0.4.0, 0.5.0 and 0.5.1 while retaining enrollment, queued data and pause state. Check both hooks after an upgrade.
- Run the scanner regression suite on Windows, macOS and Linux. The desktop plugin remains Windows-only.

## Usage Reporter 0.5.1

- Select one Node.js executable on Windows systems with multiple runtimes when the bundled runtime is unavailable.

## Usage Reporter 0.5.0

- Add opt-in team setup via a shared installation link. The public installer still defaults to local summaries.
- Submit the Codex login email and device digest only after both hooks have been reviewed. Wait for an owner decision before reporting usage.
- Support withdrawal, preserve existing enrollments and stop on account changes or rejection.

## Usage Reporter 0.4.0

- Register the Windows reporter as a second independent Codex plugin.
- Add an installer that checks file hashes and leaves both hooks for manual review.
- Show local daily and monthly usage summaries. Team reporting requires separate consent.

## Documentation assistant 2.2.1

- Focus the handoff assistant on source documentation and review.

## 2.2.0

- Build a self-contained Codex plugin with regular files and a versioned manifest.
- Include shared resources in standalone skill installs from a single canonical source.
- Clarify routing, technical review and repository baseline checks.
- Add italic Markdown conversion and cross-platform package and DOCX checks.
