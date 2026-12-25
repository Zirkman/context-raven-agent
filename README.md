# Context Raven plugin for AI coding agents

The `context-raven` plugin teaches your coding agent to work with the
[Context Raven desktop app](https://www.contextraven.com/download) on macOS and Windows:

- check whether the current project is a watched folder;
- add a project folder to Context Raven;
- open a local file in the app;
- send feedback to the Context Raven team, after you approve the exact message.

These actions need no Context Raven account.

## Install

### Claude Code

```sh
claude plugin install context-raven --marketplace Zirkman/context-raven-agent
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

The plugin carries its own Antigravity manifest (`.antigravity-plugin/plugin.json`)
and hooks (`hooks.json`), so Antigravity installs it as it is, where the
Antigravity app and CLI both read plugins. Run the same command to update.
Do not use `agy plugin import claude` for this plugin: it converts the Claude Code hook,
and the converted hook does not run in Antigravity.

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

With the server connected, two agents, for example one on your computer and one in the cloud, can
exchange messages through notes. Ask yours to agree on something with the other one: it sets up a
note for each, gives you a text for the second agent and waits for the answer.

## Update

In Claude Code, enable automatic updates for the marketplace under `/plugin`
→ **Marketplaces**, or update in a terminal:

```sh
claude plugin marketplace update context-raven
claude plugin update context-raven@context-raven
```

Then run `/reload-plugins` in an open session and send a message, or start a new session. The
**Plugin** page in Context Raven then shows the new version.

In Codex, refresh the marketplace, approve the plugin's hooks again (**Settings → Hooks** in the
Codex app, `/hooks` in the terminal) and start a new session:

```sh
codex plugin marketplace upgrade context-raven
```

For a release, bump `version` in all three `plugin.json` files (`.claude-plugin`, `.codex-plugin`, `.antigravity-plugin`) together.

## Offer Markdown in Codex on macOS

Enable the local card server in your Codex user configuration and start a local chat:

```toml
[plugins."context-raven@context-raven".mcp_servers.raven_local]
enabled = true
```

The agent can offer up to 12 Markdown files (`.md` or `.markdown`) in one row. Each button carries a short description. The card defaults to **View:** and **Hide**. The agent can supply a heading and a Hide label in the language it uses with you.

Click a description to open the file in Context Raven. The button disappears after the card receives confirmation. The row closes after the last confirmation, and **Hide** dismisses the offer at any time between opens. If an open fails, the card tells you whether to try again or request a fresh offer. A saved edit stays available at the same path.

The server keeps the target on this Mac until you hide the offer or the tool connection ends. The card callback takes the offer ID and the selected document’s position. The server does not read file contents. The path supplied by the agent is a Codex tool argument and can appear in the chat history.

- If a symlink replaces the path after the server checks it, the opener can follow that link on this Mac.
- The server answers `initialize` with MCP protocol version `2025-11-25`.

## Offer Markdown in Antigravity

In the Antigravity desktop app on macOS, the agent offers Markdown files in the same card as in Codex (checked with the server switched on). The card server ships disabled until it is checked on Windows, where macOS's Perl is absent.

## Add project folders

When adding a folder, the plugin writes the absolute path and timestamp
to `watch-requests/<uuid>.json` next to the app's `watched-folders.json`.
The app data folder is `~/Library/Application Support/com.contextraven.desktop`
on macOS and `%APPDATA%\com.contextraven.desktop` on Windows. The link carries the
request ID. Context Raven 0.1.15 or later adds the folder without asking when it
accepts the request. A compatible app adds it quietly; use `--reveal` to show it. If the plugin cannot write the file, it opens a regular
link. Regular links, including links from websites or other apps, ask by default.

## Watch projects at session start

Auto-watch is on by default in Claude Code on macOS with Context Raven 0.1.15
or later, in Codex once you trust the plugin's hooks, and in Antigravity (the working folder reaches hooks from 1.5.4, per its changelog). The hook preserves previous opt-outs and skips linked Git worktrees,
projects already in the app, and temp folders. Diagnostic mode includes temp
folders. To turn auto-watch off, create the `no-auto-watch` marker described in the
[desktop skill](plugins/context-raven/skills/context-raven/SKILL.md#auto-watch-at-session-start).
Auto-watch can re-add a folder that Context Raven removed for inactivity when you start a session there; a folder you removed yourself stays removed.

With a plugin manifest present, each Claude Code session start (including resume,
clear and compact) and the install, status, watch, open and feedback commands write
`agents/<client>.json` beside `watched-folders.json`, even when auto-watch is off.
The record contains the client, plugin version, `lastSeen` in Unix milliseconds
and `projectRoot`. The plugin uses the canonical Git root, or `null` when Git
has no working tree here. From a linked worktree it uses the parent of the
shared Git directory if the common repository is non-bare. The plugin also
updates one `activity/<id>.json` per root with `projectRoot`, `lastSeen` and
`client`. Both files stay on the computer.
Claude Code and Codex check project activity when you submit a prompt (`UserPromptSubmit`).
Antigravity checks before each model call (`PreInvocation`), which can happen several times per turn.
These hooks update the project activity record only if it is missing or not valid, or its
`lastSeen` is more than an hour old or in the future. They also write `agents/<client>.json`.
They do so if the record is missing or not valid, if its version is lower than the running
plugin, or if it has the same version and its `lastSeen` is more than an hour old or in the
future. So the app shows a new version once an open session runs the new copy of the plugin
(for example after `/reload-plugins`), without a new session. The decision of a prompt never
lowers the recorded version, because older sessions keep running the old plugin. When two
sessions write at the same moment, the lower version can remain until the next prompt of a
session with the newer plugin. Session start and the commands above always write the record.

The shell scripts round `lastSeen` down to whole seconds. When two writes race,
the recorded time can go backwards by milliseconds. For commands outside hooks,
the plugin uses a Claude Code or Codex session variable only when the script runs
from the installed copy in that client's plugin cache (`plugins/cache` in `~/.claude` or
`~/.codex`, or in `CLAUDE_CONFIG_DIR` or `CODEX_HOME`).
A manual run from a checkout still records Git project activity. With only an
inherited session variable, it writes `agents/unknown.json` and labels feedback
as `unknown`.

In Codex, the plugin declares its own `SessionStart` hooks in `.codex-plugin/plugin.json`.
They record `agents/codex.json` at session start, even when auto-watch is off, and run
auto-watch at startup on macOS only. Codex runs a plugin hook only after you approve it: in the Codex app,
open **Settings → Hooks** (or **Review hooks** in the composer when it appears); in the
terminal, run `/hooks`. Codex asks you to approve them again after each plugin update
([OpenAI: plugin-bundled hooks](https://learn.chatgpt.com/docs/hooks#plugin-bundled-hooks)). Until then Codex is
recorded only when its agent runs a skill script. The hooks use `sh` on macOS and Linux.
On Windows, the status hook calls `status.ps1` in Windows PowerShell. Group Policy execution policies (`MachinePolicy` or `UserPolicy`) can prevent these hooks from running. A live Codex
session on Windows still needs verification. If you added the `auto-watch.sh` hook to
`~/.codex/hooks.json` by hand, remove it.

In Antigravity, the plugin declares its own `SessionStart` hook in `hooks.json` at the plugin root.
Antigravity runs it in the plugin folder and sends the session's working folder as JSON on stdin,
so the hook reads the project from there. It first records `agents/antigravity.json` without a project,
then records it again with the project and runs auto-watch. Both Antigravity hooks read at most
64 KiB from stdin and print only `{}`. If a user message pushes the hook JSON over 64 KiB,
Antigravity skips the refresh for that turn and refreshes the record on the next turn that fits if an update is due.
If stdin stays open, `SessionStart` times out after 10 seconds with the first record already written.
`PreInvocation` has a 2-second timeout. Both hooks use `sh` on macOS. On Windows, where Antigravity
runs hooks with `cmd.exe`, they only print `{}` and record nothing. I found no approval step for
plugin hooks in Antigravity 1.5.25, but did not run a signed-in session to confirm it. `agy plugin validate`
warns that `hooks/hooks.json` is never loaded: that file is the Claude Code hook, and Antigravity reads only the root file.

## Feedback privacy

The desktop plugin shows a preview and asks for your approval before it
sends feedback. The request sends your message, reply-to email, app version,
operating system, plugin version and agent (in the `plugin` field), and any
images you name. The Context Raven team receives
the feedback by email. The request includes image filenames as attachment
names. Project names, local paths and other file contents stay local unless
you include them in the message or attachments.

In Codex, if the sandbox blocks feedback or a dashboard style guide download,
the agent asks for approval to run the same command outside the sandbox.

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
uses a loopback HTTP server. The View row tests run when Claude Code is available.
The Windows runtime checks need PowerShell on
Windows. Run them with `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/windows.ps1`
to check Windows PowerShell 5.1. Use `pwsh` in the same command to check
PowerShell 7.

In Claude Code, the plugin can offer files and pages from a local development server in a **View:** row above the prompt. Select an entry to open it, or hide the row.

### What the View: row runs and sends (Claude Code)

The row is a Claude Code mod (`plugins/context-raven/hooks/register.tsx`). It:

- registers one tool, `offer`. Its description tells the agent when to offer a file or a local development page. The agent provides a short label and an absolute file path or page address;
- keeps the offered paths, addresses and labels in the session's own state, nowhere else;
- accepts an address only if it is `http` or `https` on `localhost`, `127.0.0.1`, `[::1]`, a `*.localhost` name or a `*.test` name (those two are names reserved for local development; they go wherever your hosts file or DNS points them); the mod parses the address and compares its host, and refuses any other address with an error to the agent;
- when you select a file, uses its real path to choose the opener. Markdown always opens in Context Raven. With **Where files open** on the desktop **Plugin** page, a kind switched off opens in the system default app. Other files open in Context Raven if their extension is in the app's `watched-folders.json` `opens` list. With an older app that supplies no kinds, HTML also opens in Context Raven by default. The system default app handles unsupported formats and failed Context Raven handoffs. Context Raven gets the real path and the default app gets the offered path, each as a separate argument;
- keeps at most 12 entries in the row, of which at most 3 are pages: a fourth page pushes the oldest page out and never a file, one call with more than 3 pages is refused whole, and offering a page again (the same address once parsed, so `http://localhost:5173` and `http://localhost:5173/` match, but a different query or fragment does not) replaces its entry;
- when you select a page's button, starts the system's opener for addresses (`open`, `rundll32.exe url.dll,FileProtocolHandler` or `xdg-open`) with the address as a separate argument, which opens it in your default browser. The plugin makes no request to the address; your browser does.

When you ask the agent to change **Where files open**, its preference command stores the choice in `open-preferences.json` beside `watched-folders.json` in the app's config directory. Listing the settings only reads local files. The mod and the preference command send nothing off your computer.
