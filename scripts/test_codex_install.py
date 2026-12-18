"""Install and verify the built plugin in a disposable CI runner."""
import json
import sys
import os
import shutil
import subprocess
from pathlib import Path

from build import NAMES, ROOT

cli = shutil.which("codex.exe") or shutil.which("codex") or shutil.which("codex.cmd")
if not cli:
    raise SystemExit("BLOCKED Codex CLI missing")
if os.environ.get("GITHUB_ACTIONS") != "true":
    raise SystemExit("BLOCKED run on a disposable GitHub Actions runner")

plugin_id = "software-technical-docs-assistant@agent-engineering-toolkit"
subprocess.run([cli, "plugin", "marketplace", "add", str(ROOT)], check=True)
subprocess.run([cli, "plugin", "add", plugin_id, "--json"], check=True)
print("PASS Codex Marketplace and plugin install")
reporter_id = "usage-reporter@agent-engineering-toolkit"
reporter = json.loads(subprocess.check_output([cli, "plugin", "add", reporter_id, "--json"], encoding="utf-8"))
source = ROOT / "plugins/usage-reporter"
manifest = json.loads((source / ".codex-plugin/plugin.json").read_text(encoding="utf-8"))
if reporter["pluginId"] != reporter_id or reporter["version"] != manifest["version"]:
    raise SystemExit("FAIL wrong reporter package or version")
installed = Path(reporter["installedPath"])
for entry in source.rglob("*"):
    if entry.is_file() and (installed / entry.relative_to(source)).read_bytes() != entry.read_bytes():
        raise SystemExit(f"FAIL installed reporter file mismatch {entry.name}")
if (installed / "hooks/hooks.json").exists() or "hooks" in manifest:
    raise SystemExit("FAIL reporter package contains hooks")
print("PASS installed reporter version and files match the hook-free package")
if sys.platform == "win32":
    subprocess.run(["pwsh", "-NoProfile", "-File", str(ROOT / "scripts/test_usage_marketplace.ps1")], check=True)
    subprocess.run(["pwsh", "-NoProfile", "-File", str(ROOT / "scripts/test_usage_reporter.ps1")], check=True)
process = subprocess.Popen([cli, "app-server"], stdin=subprocess.PIPE,
                           stdout=subprocess.PIPE, text=True, encoding="utf-8")
try:
    def call(identifier, method, params):
        process.stdin.write(json.dumps(dict(id=identifier, method=method, params=params)) + "\n")
        process.stdin.flush()
        for line in process.stdout:
            message = json.loads(line)
            if message.get("id") == identifier:
                return message["result"]
        raise RuntimeError(f"No app-server reply: {method}")

    call(1, "initialize", {"clientInfo": {"name": "package_ci", "version": "1"},
                           "capabilities": {"experimentalApi": True}})
    result = call(2, "skills/list", {"cwds": [str(ROOT)], "forceReload": True})
    seen = {s["name"].split(":")[-1] for d in result["data"] for s in d["skills"]
            if s.get("pluginId") == plugin_id and s["enabled"]}
    if seen != set(NAMES):
        raise SystemExit(f"FAIL plugin skill discovery: {sorted(seen)}")
    print("PASS Codex discovered both installed plugin skills")
    scopes = call(3, "hooks/list", {})["data"]
    if not scopes or any(h.get("pluginId") == reporter_id for scope in scopes for h in scope["hooks"]):
        raise SystemExit("FAIL expected no hooks from the installed usage reporter")
    print("PASS Codex confirms the usage reporter registers no hooks")
finally:
    process.terminate()
    process.wait(timeout=10)
