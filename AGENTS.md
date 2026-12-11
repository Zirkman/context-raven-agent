# AGENTS.md — context-raven-agent

Plugins for Claude Code and Codex that teach an agent to work with the Context Raven desktop app (https://www.contextraven.com). This repository only calls the app's public surfaces: the `contextraven://watch` link, the `watched-folders.json` mirror, the feedback endpoint, and the public dashboard style guide (`GET https://api.contextraven.com/api/public/dashboard-style`). The cloud vault is the standalone MCP server (https://www.contextraven.com/mcp), not a plugin.

Rules for contributors and agents:
- Public repository: never commit secrets, personal paths, e-mail addresses or private data.
- Shell scripts: POSIX `sh` for macOS/Linux, PowerShell 5.1-compatible `.ps1` for Windows. Shipped scripts use only what the OS provides (`curl`, `awk`, `od`); `python3` is allowed in `tests/` only.
- Every script behaviour has a test in `tests/` (run `sh tests/run.sh`; Windows: `powershell.exe -NoProfile -File tests/windows.ps1`).
- The Codex card server uses system `/usr/bin/perl` on macOS because Codex starts a plugin MCP server as a command and macOS provides no other JSON-capable runtime for it.
- The Codex card test (`tests/codex-card.cjs`) uses Node and is skipped when `node` is absent.
- A release bumps `version` in all three `plugin.json` files (`.claude-plugin`, `.codex-plugin`, `.antigravity-plugin`) together.
- English in code, docs and SKILL.md files.
