# Context Raven plugin for AI coding agents

The `context-raven` plugin teaches your coding agent to work with the
[Context Raven desktop app](https://www.contextraven.com/download) on macOS and Windows:

- check whether the current project is a watched folder;
- ask the app to watch a project (the app always asks you before it adds a new folder);
- open a local file in the app;
- send feedback to the Context Raven team, after you approve the exact message.

These actions need no Context Raven account.

## Install

### Claude Code

```sh
claude plugin marketplace add Zirkman/context-raven-agent
claude plugin install context-raven@context-raven
```

### Codex

```sh
codex plugin marketplace add Zirkman/context-raven-agent
codex plugin add context-raven@context-raven
```

### Antigravity

With the Antigravity command-line tool `agy`:

```sh
agy plugin install https://github.com/Zirkman/context-raven-agent/tree/main/plugins/context-raven
```

Antigravity converts the Claude Code plugin and installs it where the
Antigravity app and CLI both read plugins. Run the same command to update.
Automatic tracking at session start does not run in Antigravity.

### Other agents

Agents that read Agent Skills (Cursor, GitHub Copilot, OpenCode, Windsurf and
others) get the skill through the `skills` CLI:

```sh
npx skills add Zirkman/context-raven-agent
```

It installs into the current project; add `-g` for your user and `-a <agent>`
to choose agents. Update with `npx skills update`.

Install the plugin in your client and start a new session. If the app is
missing, the agent offers to install it the first time you check or watch a
folder or open a file. The agent runs the
installer after you confirm. The plugin offers installers for Apple silicon
Macs, Windows x64, and Windows 11 on ARM.

## Cloud vault (optional)

The cloud vault is not part of this plugin. Connect the Context Raven MCP server
directly; your client asks you to sign in on first use.

```sh
# Claude Code
claude mcp add --transport http contextraven https://mcp.contextraven.com/
# Codex
codex mcp add contextraven --url https://mcp.contextraven.com/ && codex mcp login contextraven
```

Claude.ai and other clients: https://www.contextraven.com/mcp

## Update

In Claude Code, enable automatic updates for the marketplace under `/plugin`
→ **Marketplaces**, or update in a terminal:

```sh
claude plugin marketplace update context-raven
claude plugin update context-raven@context-raven
```

In Codex, refresh the marketplace and start a new session:

```sh
codex plugin marketplace upgrade context-raven
```

For a release, bump `version` in both `plugin.json` files together.

## Watch projects at session start

Auto-watch starts disabled. The [desktop skill](plugins/context-raven/skills/context-raven/SKILL.md)
shows how to enable it in Claude Code on macOS. The hook stores the roots it
has asked about in a local file. It skips projects in temp folders unless you
turn on diagnostic mode, which also watches agents' scratch repositories.

Codex does not run plugin hooks. On macOS, merge this `SessionStart` entry into
`~/.codex/hooks.json`, replace the example path with the installed script's
absolute path, enable the flag the skill describes, then review and trust the
hook in Codex with `/hooks`.

```json
{
  "hooks": {
    "SessionStart": [
      {
        "matcher": "startup",
        "hooks": [
          {
            "type": "command",
            "command": "sh \"/absolute/path/to/plugins/context-raven/skills/context-raven/scripts/auto-watch.sh\""
          }
        ]
      }
    ]
  }
}
```

## Feedback privacy

The desktop plugin shows a preview and asks for your approval before it
sends feedback. The request sends your message, reply-to email, app version,
operating system, and any images you name. The Context Raven team receives
the feedback by email. The request includes image filenames as attachment
names. Project names, local paths and other file contents stay local unless
you include them in the message or attachments.

Besides feedback, the plugin makes two other kinds of network request. One
downloads the app installer from downloads.contextraven.com, and only after
you agree. The other is a plain `GET` of the public dashboard style guide from
api.contextraven.com (`/api/public/dashboard-style`). The agent makes it with
`curl` before it writes a dashboard-style HTML page. This request sends nothing
but the request itself: no message, no file, no project name and no account.
The plugin collects no usage data and no conversation content. Privacy policy:
https://www.contextraven.com/privacy

## Local checks

Run `tests/run.sh` with Python 3, Git and curl available. The feedback check
uses a loopback HTTP server. The Windows runtime checks need PowerShell on
Windows. Run them with `powershell.exe -NoProfile -File tests/windows.ps1`
to check Windows PowerShell 5.1. Use `pwsh` in the same command to check
PowerShell 7.

In Claude Code, the plugin can offer files and pages from a local development server in a **View:** row above the prompt. Select an entry to open it, or hide the row.

### What the View: row runs and sends (Claude Code)

The row is a Claude Code mod (`plugins/context-raven/hooks/register.tsx`). It:

- registers one tool, `offer`, which the agent calls with a short label and either an absolute file path or the address of a page on a local development server;
- adds a short paragraph to the system prompt that tells the agent when to use `offer`, only where Claude Code can draw the row;
- keeps the offered paths, addresses and labels in the session's own state, nowhere else;
- accepts an address only if it is `http` or `https` on `localhost`, `127.0.0.1`, `[::1]`, a `*.localhost` name or a `*.test` name (those two are names reserved for local development; they go wherever your hosts file or DNS points them); the mod parses the address and compares its host, and refuses any other address with an error to the agent;
- when you select a file's button, starts a program to open that file, with the path passed as a separate argument. Markdown and HTML files open in Context Raven (macOS `open -a "Context Raven"`; Windows the plugin's `open.ps1`; Linux `open.sh`). Any other file opens in Context Raven only if the app lists its extension as one it opens and the file lies inside a folder the app watches.; otherwise it opens in the system's default app (`open`, the Windows file handler or `xdg-open`). The mod resolves the file's real path once (following links) and uses it both to decide and as the path it hands to Context Raven (on Windows without the `\\?\` prefix, so a file on a network share is `\\server\share\…`); the default app gets the path as offered. To decide this, the mod reads the app's `watched-folders.json` file (macOS `~/Library/Application Support/com.contextraven.desktop/`, Windows `%APPDATA%\com.contextraven.desktop\`) through the engine's file API: its watched folder paths and its `opens` list. An app version without `opens`, a missing file or an unreadable file means the default app opens everything except Markdown and HTML; Linux has no app, so the mod reads nothing there. If the Context Raven opener fails, it starts the system's default opener instead;
- keeps at most 12 entries in the row, of which at most 3 are pages: a fourth page pushes the oldest page out and never a file, one call with more than 3 pages is refused whole, and offering a page again (the same address once parsed, so `http://localhost:5173` and `http://localhost:5173/` match, but a different query or fragment does not) replaces its entry;
- when you select a page's button, starts the system's opener for addresses (`open`, `rundll32.exe url.dll,FileProtocolHandler` or `xdg-open`) with the address as a separate argument, which opens it in your default browser. The plugin makes no request to the address; your browser does.

The mod makes no network requests and sends nothing off your computer.
