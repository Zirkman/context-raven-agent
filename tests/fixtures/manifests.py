"""Validate the public JSON and the catalog entries consumed by each client."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

repo = Path(sys.argv[1])
names = ("context-raven",)
for path in repo.rglob("*.json"):
    if not any(part in (".git", ".orchestrate") for part in path.relative_to(repo).parts):
        json.loads(path.read_text(encoding="utf-8"))


def read(path):
    try:
        return json.loads((repo / path).read_text(encoding="utf-8"))
    except FileNotFoundError:
        raise SystemExit(f"FAIL manifest-layout missing {path}")


def check_installation_offer(skill):
    instructions = " ".join(skill.split())
    assert ("For `app-missing` on macOS, check once without `--cached` to find apps outside the "
            "usual locations. If the app is still missing, follow the installation offer below."
            in instructions), "FAIL install-confirm-cached-missing"
    offer = skill.split("## Offer installation\n", 1)[1].split("\n## ", 1)[0]
    instructions = " ".join(offer.split())
    assert ("If the decline marker exists and the user has not explicitly asked to open a file "
            "or watch a folder in Context Raven, give any file path and stop here.") in instructions, "FAIL install-decline-review"
    assert "and any file path, and stop the requested action before any handoff." in instructions, "FAIL install-decline-stop"
    assert ("After an explicit yes, clear the decline marker and run the installer" in instructions), "FAIL install-decline-after-consent"
    assert "with a 10-minute tool timeout." in instructions, "FAIL install-tool-timeout"
    assert "Never run two installers in parallel." in instructions, "FAIL install-no-parallel"
    assert ("If the sandbox blocks it, ask the user to approve running the installer outside the sandbox."
            in instructions), "FAIL install-codex-escalation"

    commands = dict(re.findall(r"^\| ([^|]+?) \| `([^`]+)` \|", offer, flags=re.MULTILINE))
    with tempfile.TemporaryDirectory(prefix="context-raven-decline-") as directory:
        env = dict(os.environ, XDG_CONFIG_HOME=directory)
        marker = Path(directory) / "context-raven-agent/install-declined"

        def run(action):
            command = commands["Set decline marker path"] + "\n" + commands[action]
            return subprocess.run(["sh", "-c", command], env=env, check=False).returncode

        assert run("Check for a decline") == 1, "FAIL install-decline-initial"
        assert run("Record a decline") == 0 and marker.is_file(), "FAIL install-decline-write"
        assert run("Check for a decline") == 0, "FAIL install-decline-persistent"
        assert run("Clear a decline") == 0 and not marker.exists(), "FAIL install-decline-clear"
        assert run("Check for a decline") == 1, "FAIL install-decline-cleared"


claude = read(".claude-plugin/marketplace.json")
codex = read(".agents/plugins/marketplace.json")
assert claude["name"] == codex["name"] == "context-raven"
for catalog in (claude, codex):
    assert [entry["name"] for entry in catalog["plugins"]] == list(names)
versions = set()
for index, name in enumerate(names):
    base = f"plugins/{name}"
    path = "./" + base
    assert claude["plugins"][index]["source"] == path
    assert codex["plugins"][index]["source"] == {"source": "local", "path": path}
    assert codex["plugins"][index]["policy"] == {
        "installation": "AVAILABLE",
        "authentication": "ON_USE",
    }
    claude_manifest = read(f"{base}/.claude-plugin/plugin.json")
    codex_manifest = read(f"{base}/.codex-plugin/plugin.json")
    for manifest in (claude_manifest, codex_manifest):
        assert manifest["name"] == name
        assert manifest["description"]
        versions.add(manifest["version"])
    assert claude_manifest["description"] == codex_manifest["description"]
    assert claude_manifest["author"] == {"name": "Context Raven"}
    assert claude_manifest["homepage"] == "https://www.contextraven.com"
    assert codex_manifest["skills"] == "./skills/"
    assert "hooks" not in codex_manifest
    skill = (repo / base / "skills" / name / "SKILL.md").read_text(encoding="utf-8")
    assert skill.startswith(f"---\nname: {name}\ndescription: ")
    # Keep the skill within its loading budget and preserve its safety rules.
    assert len(skill.splitlines()) <= 145
    check_installation_offer(skill)
assert len(versions) == 1 and re.fullmatch(r"\d+\.\d+\.\d+", next(iter(versions))), "FAIL manifest-versions differ"
assert not (repo / "plugins/context-raven/.mcp.json").exists()
assert not (repo / "plugins/context-raven-cloud").exists(), "FAIL manifest-layout: the cloud vault is the standalone MCP server"
hook_config = read("plugins/context-raven/hooks/hooks.json")
assert hook_config["modules"] == ["./register.tsx"], "FAIL hook-modules"
hooks = hook_config["hooks"]
assert list(hooks) == ["SessionStart"]
hook = hooks["SessionStart"][0]["hooks"][0]
assert hook["type"] == "command"
expected_command = "echo @'\n' > /dev/null\n# PowerShell discards this literal here-string. sh runs the guarded hook.\nif [ -n \"$CLAUDE_PLUGIN_ROOT\" ] && [ -z \"$PLUGIN_ROOT\" ]; then sh \"$CLAUDE_PLUGIN_ROOT/skills/context-raven/scripts/auto-watch.sh\"; fi\nexit 0\n: '\n'@ > $null"
assert hooks["SessionStart"] == [{"matcher": "startup", "hooks": [{"type": "command", "command": expected_command}]}], "FAIL hook-session-start-changed"
assert "shell" not in hook, "FAIL hook-default-shell must support native PowerShell"
print(f"PASS manifest-layout and aligned plugin versions ({next(iter(versions))})")
