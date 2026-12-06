"""Validate the public JSON and the catalog entries consumed by each client."""

import json
from pathlib import Path
import re
import sys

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
    assert len(skill.splitlines()) <= 120
assert len(versions) == 1 and re.fullmatch(r"\d+\.\d+\.\d+", next(iter(versions))), "FAIL manifest-versions differ"
assert not (repo / "plugins/context-raven/.mcp.json").exists()
assert not (repo / "plugins/context-raven-cloud").exists(), "FAIL manifest-layout: the cloud vault is the standalone MCP server"
hooks = read("plugins/context-raven/hooks/hooks.json")["hooks"]
assert list(hooks) == ["SessionStart"]
hook = hooks["SessionStart"][0]["hooks"][0]
assert hook["type"] == "command"
assert "shell" not in hook, "FAIL hook-default-shell must support native PowerShell"
print(f"PASS manifest-layout and aligned plugin versions ({next(iter(versions))})")
