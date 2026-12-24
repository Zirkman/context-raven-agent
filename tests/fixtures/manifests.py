"""Validate the public JSON and the catalog entries consumed by each client."""

import codecs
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
        raw = path.read_bytes()
        if (path.relative_to(repo).parts[0] == "plugins" and
                (path.name in ("plugin.json", "hooks.json") or path.match("mcp*.json")) and
                raw.startswith(codecs.BOM_UTF8)):
            raise SystemExit(f"FAIL manifest-utf8-bom {path.relative_to(repo)}")
        json.loads(raw.decode("utf-8"))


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
    antigravity_manifest = read(f"{base}/.antigravity-plugin/plugin.json")
    for manifest in (claude_manifest, codex_manifest, antigravity_manifest):
        assert manifest["name"] == name
        assert manifest["description"]
        versions.add(manifest["version"])
    assert claude_manifest["description"] == codex_manifest["description"] == antigravity_manifest["description"]
    assert claude_manifest["author"] == {"name": "Context Raven"}
    assert claude_manifest["homepage"] == "https://www.contextraven.com"
    assert codex_manifest["skills"] == "./skills/"
    # Codex reads hooks/hooks.json strictly (it rejects the Claude mod's "modules" key) unless the
    # manifest declares its own hooks, so this declaration is what keeps Codex from dropping the plugin's hooks.
    codex_session_start = codex_manifest.get("hooks", {}).get("hooks", {}).get("SessionStart")
    assert codex_session_start, "FAIL codex-manifest-hooks"
    codex_auto_group, codex_seen_group = codex_session_start
    assert codex_auto_group.get("matcher") == "startup", "FAIL codex-hook-startup-only"
    assert "matcher" not in codex_seen_group, "FAIL codex-seen-hook-every-start"
    codex_auto, = codex_auto_group["hooks"]
    codex_seen, = codex_seen_group["hooks"]
    # No "async": a Codex run that ends right after the first turn lost the handoff with it (measured, 0.170.0).
    assert all(hook["type"] == "command" and set(hook) <= {"type", "command", "timeout"}
               for hook in (codex_auto, codex_seen)), "FAIL codex-hook-fields"
    # Codex waits for every SessionStart hook before the first model request and defaults to 600 seconds.
    assert all(type(hook.get("timeout")) is int and 0 < hook["timeout"] <= 30
               for hook in (codex_auto, codex_seen)), "FAIL codex-hook-timeout"
    # Antigravity converts a Claude Code plugin by rewriting its hooks, and the converted copy keeps the
    # Claude-only PLUGIN_ROOT veto while Antigravity sets PLUGIN_ROOT (agy 1.5.25 conversion, measured; the
    # run itself was not observed). A manifest of its own makes it load the plugin as it is, and then it reads
    # hooks only from hooks.json at the plugin root, in its own format: named hooks, SessionStart as a flat list.
    agy_hooks = read(f"{base}/hooks.json")
    assert list(agy_hooks) == [name], "FAIL antigravity-hooks-layout"
    agy_session_start = agy_hooks[name].get("SessionStart")
    assert set(agy_hooks[name]) == {"SessionStart", "PreInvocation"} and agy_session_start, "FAIL antigravity-hooks-layout"
    agy_hook, = agy_session_start
    assert agy_hook.get("type") == "command" and set(agy_hook) <= {"type", "command", "timeout"}, "FAIL antigravity-hook-fields"
    # Hooks block the agent loop (no async), and the default timeout is 30 seconds.
    assert type(agy_hook.get("timeout")) is int and 0 < agy_hook["timeout"] <= 10, "FAIL antigravity-hook-timeout"
    agy_offer = read(f"{base}/mcp_config.json")["mcpServers"]["raven_local"]
    assert agy_offer["command"] == "/usr/bin/perl", "FAIL antigravity-offer-command"
    assert agy_offer["args"] == ["${PLUGIN_ROOT}/codex-offer/server.pl"], "FAIL antigravity-offer-path"
    assert agy_offer["disabled"] is True, "FAIL antigravity-offer-default"
    assert agy_offer["env"]["CONTEXT_RAVEN_SEEN_CLIENT"] == "antigravity", "FAIL antigravity-offer-client"
    codex_offer = read(f"{base}/codex-offer/mcp.json")["mcpServers"]["raven_local"]
    assert codex_offer["enabled"] is False, "FAIL codex-offer-default"
    assert codex_offer["env"]["CONTEXT_RAVEN_SEEN_CLIENT"] == "codex", "FAIL codex-offer-client"
    skill = (repo / base / "skills" / name / "SKILL.md").read_text(encoding="utf-8")
    assert skill.startswith(f"---\nname: {name}\ndescription: ")
    # Keep the skill within its loading budget and preserve its safety rules.
    assert len(skill.splitlines()) <= 145
    for guide in ("writing.md", "notes.md"):
        assert f"read `{guide}`" in skill and (repo / base / "skills" / name / guide).is_file(), f"FAIL skill-guide {guide}"
    check_installation_offer(skill)
assert len(versions) == 1 and re.fullmatch(r"\d+\.\d+\.\d+", next(iter(versions))), "FAIL manifest-versions differ"
assert not (repo / "plugins/context-raven/.mcp.json").exists()
assert not (repo / "plugins/context-raven-cloud").exists(), "FAIL manifest-layout: the cloud vault is the standalone MCP server"
hook_config = read("plugins/context-raven/hooks/hooks.json")
assert hook_config["modules"] == ["./register.tsx"], "FAIL hook-modules"
hooks = hook_config["hooks"]
assert set(hooks) == {"SessionStart", "UserPromptSubmit"}, "FAIL prompt-claude-hook"
for config in (hooks, codex_manifest["hooks"]["hooks"]):
    group, = config["UserPromptSubmit"]
    prompt, = group["hooks"]
    assert "matcher" not in group and prompt["type"] == "command" and prompt["async"] is True
assert codex_manifest["hooks"]["hooks"]["UserPromptSubmit"][0]["hooks"][0]["timeout"] == 10
agy_prompt, = agy_hooks[name]["PreInvocation"]
assert agy_prompt["type"] == "command" and 0 < agy_prompt["timeout"] <= 2
auto_group, seen_group = hooks["SessionStart"]
assert "matcher" not in seen_group, "FAIL seen-hook-startup-only"
auto_watch, = auto_group["hooks"]
seen, = seen_group["hooks"]
assert auto_group == {"matcher": "startup", "hooks": [auto_watch]}, "FAIL hook-session-start-changed"
assert all(hook["type"] == "command" and "shell" not in hook for hook in (auto_watch, seen)), "FAIL hook-default-shell must support native PowerShell"
assert not auto_watch.get("async") and seen.get("async") is True, "FAIL seen-hook-not-async"
print(f"PASS manifest-layout and aligned plugin versions ({next(iter(versions))})")
