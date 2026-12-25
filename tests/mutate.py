"""Run a clean control and named regressions in disposable repository copies."""

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


SCRIPT_DIR = "plugins/context-raven/skills/context-raven/scripts"
# Read, not typed: a release bump must not break the anchor below.
CURRENT_VERSION = json.loads((Path(__file__).resolve().parents[1] / "plugins/context-raven/.codex-plugin/plugin.json")
                             .read_text(encoding="utf-8"))["version"]
MUTATIONS = {
    "prompt-no-hook": (
        "plugins/context-raven/hooks/hooks.json", '"UserPromptSubmit": [', '"UserPromptSubmit": [], "disabled": [',
        "prompt-claude-hook",
    ),
    "prompt-no-antigravity-hook": (
        "plugins/context-raven/hooks.json", '"PreInvocation": [', '"UserPromptSubmit": [', "prompt-antigravity-hook",
    ),
    "prompt-no-throttle": (
        "status.sh", 'raven_keeps_record "$record" activity "$seen"', 'false', "prompt-hour",
    ),
    "prompt-ignore-cwd": (
        "status.sh", 'head -c 65536 | raven_json hook-input',
        'head -c 65536 | sed \'s/"cwd":/"ignored":/g\' | raven_json hook-input', "prompt-antigravity-cwd",
    ),
    "prompt-no-future-bound": (
        "status.sh", " || last_seen + 0 > now + 999", "", "prompt-future",
    ),
    "prompt-short-hour": (
        "status.sh", "now - 3600000", "now - 60000", "prompt-hour",
    ),
    "prompt-write-error": (
        "status.sh", '"$@" >/dev/null 2>&1\n            exit 0', '"$@" >/dev/null 2>&1\n            exit $?',
        "prompt-write-error",
    ),
    "prompt-agent-never": (
        "status.sh", 'raven_write_seen_file "$agents" "$client" \\',
        '[ "${2-}" = --prompt ] || raven_write_seen_file "$agents" "$client" \\', "prompt-agent-outside-git",
    ),
    "prompt-agent-coupled": (
        "status.sh", 'raven_write_seen_file "$agents" "$client" \\',
        '[ "${2-}" = --prompt ] && [ -n "$(ls "$data_dir/activity" 2>/dev/null)" ] || raven_write_seen_file "$agents" "$client" \\',
        "prompt-agent-independent",
    ),
    "prompt-agent-string-compare": (
        "status.sh", 'if (left[i] + 0 > right[i] + 0) return 1\n                if (left[i] + 0 < right[i] + 0) return -1',
        'if (left[i] "" > right[i] "") return 1\n                if (left[i] "" < right[i] "") return -1',
        "prompt-agent-numeric",
    ),
    "prompt-agent-no-guard": (
        "status.sh", "if (order != 0) return order > 0", "if (order != 0) return 0", "prompt-agent-higher",
    ),
    "prompt-agent-lowers-unfamiliar": (
        "status.sh", r'part[2] !~ /^[0-9]+\.[0-9]+\.[0-9]+$/) return 1', r'part[2] !~ /^[0-9]+\.[0-9]+\.[0-9]+$/) return 0',
        "prompt-agent-unfamiliar",
    ),
    "prompt-agent-no-throttle": (
        "status.sh", "return fresh(part[3] + 0)", "return 0", "prompt-agent-fresh",
    ),
    "prompt-agent-never-stale": (
        "status.sh", "return fresh(part[3] + 0)", "return 1", "prompt-agent-hour",
    ),
    "prompt-agent-broken-kept": (
        "status.sh", "if (!value(mode, 0) || invalid) exit 1", 'if (!value(mode, 0) || invalid) exit (mode != "agent")',
        "prompt-agent-broken",
    ),
    "prompt-agent-needs-git": (
        "status.sh", '    record="$agents/$client.json"\n',
        '    [ "${2-}" != --prompt ] || [ -n "$root" ] || exit 0\n    record="$agents/$client.json"\n',
        "prompt-agent-outside-git",
    ),
    # Commands outside a prompt must lower a higher version too.
    "prompt-agent-guards-session-start": (
        "status.sh", 'if [ "${2-}" != --prompt ] || ! raven_keeps_record "$record" agent',
        'if { [ "${2-}" != --prompt ] && ! grep -qs 99.0.0 "$record"; } || ! raven_keeps_record "$record" agent',
        "prompt-agent-session-start",
    ),
    "prompt-agent-blank-kept": (
        "status.sh", "recorded ~ /^[[:space:]]*$/", 'recorded == ""', "prompt-agent-blank",
    ),
    "prompt-agent-no-size-limit": (
        "status.sh", 'raven_keeps_record "$record" agent "$client$raven_nl$version$raven_nl$seen"',
        'raven_json agent "$client$raven_nl$version$raven_nl$seen" < "$record"', "prompt-agent-oversized",
    ),
    "prompt-activity-no-size-limit": (
        "status.sh", 'raven_keeps_record "$record" activity "$seen"', 'raven_json activity "$seen" < "$record"',
        "prompt-activity-oversized",
    ),
    "prompt-noisy": (
        "plugins/context-raven/hooks/hooks.json", r'--prompt >/dev/null 2>&1 ;;\n    esac',
        r'--prompt >/dev/null 2>&1; echo noise ;;\n    esac', "prompt-claude-code-output",
    ),
    # Mutations change one decision at a time and must reach the named assertion.
    "seen-skip-session-start": (
        "status.sh",
        '        if [ -n "$script_dir" ]; then raven_write_seen "$script_dir" >/dev/null 2>&1 || :; fi\n'
        '        if [ "$#" -eq 1 ] && [ "$1" = --session-start ]; then exit 0; fi',
        '        if [ "$#" -eq 1 ] && [ "$1" = --session-start ]; then exit 0; fi\n'
        '        if [ -n "$script_dir" ]; then raven_write_seen "$script_dir" >/dev/null 2>&1 || :; fi',
        "seen-session-start",
    ),
    "seen-skip-status": (
        "status.sh", 'if [ -n "$script_dir" ]; then raven_write_seen "$script_dir" >/dev/null 2>&1 || :; fi',
        'if [ "${1-}" = --session-start ]; then raven_write_seen "$script_dir" >/dev/null 2>&1 || :; fi', "seen-codex",
    ),
    "seen-block-auto-watch": (
        "auto-watch.sh", '[ "${CONTEXT_RAVEN_AUTO_WATCH_HOOK:-}" = 1 ] || ', "", "seen-auto-watch-blocking",
    ),
    "seen-block-nested-watch": (
        "watch.sh", '[ "${CONTEXT_RAVEN_AUTO_WATCH_HOOK:-}" = 1 ] || ', "", "seen-auto-watch-nested-blocking",
    ),
    "seen-synchronous-hook": (
        "plugins/context-raven/hooks/hooks.json", '"async": true', '"async": false', "seen-hook-not-async",
    ),
    "seen-skip-hook-guard": (
        "plugins/context-raven/hooks/hooks.json",
        r' && [ -z \"$PLUGIN_ROOT\" ]; then\n    scripts=',
        r'; then\n    scripts=', "seen-guard-only-claude",
    ),
    "seen-direct-write": (
        "status.sh", 'mv -f -- "$tmp" "$file"',
        'case "$1" in */agents) cat "$tmp" > "$file" ;; *) mv -f -- "$tmp" "$file" ;; esac', "seen-atomic",
    ),
    "seen-public-mode": (
        "status.sh", 'mv -f -- "$tmp" "$file"', 'chmod 644 "$tmp" && mv -f -- "$tmp" "$file"', "seen-mode",
    ),
    "seen-codex-skip-path": (
        "status.sh", ' && raven_in_plugin_cache "$1" "${CODEX_HOME:-$HOME/.codex}"; then', '; then', "seen-codex-repo",
    ),
    "seen-no-codex-client": (
        "status.sh", ' && raven_in_plugin_cache "$1" "${CODEX_HOME:-$HOME/.codex}"; then', ' && false; then', "seen-codex",
    ),
    "seen-cache-unresolved": (
        "status.sh", 'cache=$(cd -P -- "$2/plugins/cache" 2>/dev/null && pwd -P) || exit 1', 'cache=$2/plugins/cache',
        "seen-codex-linked-home",
    ),
    "seen-cache-marketplace": (
        "status.sh", '"$2/plugins/cache" 2>', '"$2/plugins" 2>', "seen-codex-marketplace",
    ),
    "seen-codex-ignore-home": (
        "status.sh", '"${CODEX_HOME:-$HOME/.codex}"', '"$HOME/.codex"', "seen-codex-custom-home",
    ),
    "seen-claude-ignore-home": (
        "status.sh", '"${CLAUDE_CONFIG_DIR:-$HOME/.claude}"', '"$HOME/.claude"', "seen-claude-custom-home",
    ),
    "seen-inherited-git-dir": (
        "status.sh", "    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR\n", "", "seen-inherited-git",
    ),
    "seen-codex-skip-env": (
        "status.sh", '[ -n "${CODEX_THREAD_ID:-}" ]',
        'true', "seen-claude-other",
    ),
    "seen-codex-any-host": (
        "status.sh", '"${CODEX_HOME:-$HOME/.codex}"', '"$HOME/.claude"', "seen-codex",
    ),
    "seen-claude-skip-path": (
        "status.sh", ' &&\n            raven_in_plugin_cache "$1" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; then', '; then', "seen-claude-repo",
    ),
    "seen-no-claude-client": (
        "status.sh", 'raven_in_plugin_cache "$1" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"', 'false', "seen-installed-claude",
    ),
    "seen-claude-skip-env": (
        "status.sh", '[ -n "${CLAUDECODE:-}" ]',
        'true', "seen-claude-manual",
    ),
    "seen-claude-any-host": (
        "status.sh", '"${CLAUDE_CONFIG_DIR:-$HOME/.claude}"', '"$HOME/.codex"', "seen-claude-other",
    ),
    "seen-no-antigravity-client": (
        "status.sh", "plugins/*) printf '%s\\n' antigravity", "plugins/*) printf '%s\\n' unknown", "seen-antigravity",
    ),
    "seen-seconds": (
        "status.sh", "seen=$(date +%s)000", "seen=$(date +%s)", "seen-timestamp",
    ),
    "seen-failure-noisy": (
        "status.sh", 'then raven_write_seen "$script_dir" >/dev/null 2>&1 || :; fi',
        'then raven_write_seen "$script_dir" >/dev/null || :; fi', "seen-failed-rename-output",
    ),
    "seen-failure-exit": (
        "status.sh", 'then raven_write_seen "$script_dir" >/dev/null 2>&1 || :; fi',
        'then raven_write_seen "$script_dir" >/dev/null 2>&1 || exit 1; fi', "seen-failed-rename-exit",
    ),
    "seen-root-toplevel": (
        "status.sh", "root=$(raven_git_root --main-worktree)", "root=$(git rev-parse --show-toplevel)", "seen-main-worktree",
    ),
    "seen-activity-fixed-id": (
        "status.sh", 'raven_write_seen_file "$data_dir/activity" "$id"',
        'raven_write_seen_file "$data_dir/activity" fixed', "seen-activity-two-roots",
    ),
    "seen-activity-per-client": (
        "status.sh", 'raven_write_seen_file "$data_dir/activity" "$id"',
        'raven_write_seen_file "$data_dir/activity" "$id-$client"', "seen-activity-same-root",
    ),
    "seen-activity-direct-write": (
        "status.sh", 'mv -f -- "$tmp" "$file"',
        'case "$1" in */activity) cat "$tmp" > "$file" ;; *) mv -f -- "$tmp" "$file" ;; esac', "seen-activity-atomic",
    ),
    "seen-activity-outside-git": (
        "status.sh", 'if [ -n "$root" ]; then\n        checksum=', 'if :; then\n        checksum=', "seen-activity-outside-git",
    ),
    "seen-hook-startup-only": (
        "plugins/context-raven/hooks/hooks.json", '      {\n        "hooks": [',
        '      {\n        "matcher": "startup",\n        "hooks": [', "seen-hook-startup-only",
    ),
    "seen-hook-git-bash": (
        "plugins/context-raven/hooks/hooks.json", "Windows_NT) powershell.exe -NoProfile -ExecutionPolicy",
        "Windows_NT) powershell.exe -ExecutionPolicy", "seen-hook-git-bash",
    ),
    "seen-codex-hook-double": (
        "plugins/context-raven/.codex-plugin/plugin.json", "env CONTEXT_RAVEN_AUTO_WATCH_HOOK=1 sh", "env sh", "seen-codex-hook-auto-blocking",
    ),
    "seen-auto-watch-flagless": (
        "auto-watch.sh", 'if CONTEXT_RAVEN_AUTO_WATCH_HOOK=1 "$script_dir/watch.sh"',
        'if "$script_dir/watch.sh"', "seen-auto-watch-flagless-writes",
    ),
    "codex-hooks-undeclared": (
        "plugins/context-raven/.codex-plugin/plugin.json", '  "hooks": {\n    "hooks": {', '  "hooksX": {\n    "hooks": {', "codex-manifest-hooks",
    ),
    "codex-hook-every-start": (
        "plugins/context-raven/.codex-plugin/plugin.json", '"matcher": "startup",\n          "hooks"', '"hooks"', "codex-hook-startup-only",
    ),
    "codex-seen-hook-every-start": (
        "plugins/context-raven/.codex-plugin/plugin.json", '{\n          "hooks": [\n            {\n              "type": "command",\n              "timeout": 10,',
        '{\n          "matcher": "startup",\n          "hooks": [\n            {\n              "type": "command",\n              "timeout": 10,',
        "codex-seen-hook-every-start",
    ),
    "codex-hook-no-client": (
        "plugins/context-raven/.codex-plugin/plugin.json", "env CONTEXT_RAVEN_SEEN_CLIENT=codex sh", "env sh", "seen-codex-hook-agent-writes",
    ),
    "codex-hook-client-ignored": (
        "status.sh", '[ "${CONTEXT_RAVEN_SEEN_CLIENT:-}" = codex ]', '[ "${CONTEXT_RAVEN_SEEN_CLIENT:-}" = never ]',
        "prompt-codex-record",
    ),
    "codex-hook-async": (
        "plugins/context-raven/.codex-plugin/plugin.json", '"matcher": "startup",\n          "hooks": [\n            {\n              "type": "command",\n              "timeout": 10,', '"matcher": "startup",\n          "hooks": [\n            {\n              "type": "command",\n              "timeout": 10,\n              "async": true,', "codex-hook-fields",
    ),
    "codex-seen-hook-default-timeout": ("plugins/context-raven/.codex-plugin/plugin.json", '{\n          "hooks": [\n            {\n              "type": "command",\n              "timeout": 10,', '{\n          "hooks": [\n            {\n              "type": "command",\n              "timeout": 600,', "codex-hook-timeout"),
    "codex-auto-hook-no-timeout": ("plugins/context-raven/.codex-plugin/plugin.json", '"matcher": "startup",\n          "hooks": [\n            {\n              "type": "command",\n              "timeout": 10,', '"matcher": "startup",\n          "hooks": [\n            {\n              "type": "command",', "codex-hook-timeout"),
    "codex-auto-hook-prints": (
        "plugins/context-raven/.codex-plugin/plugin.json", 'auto-watch.sh\\" >/dev/null 2>&1; exit 0', 'auto-watch.sh\\"', "seen-codex-hook-silent-handoff",
    ),
    "codex-hook-exit-status": (
        "plugins/context-raven/.codex-plugin/plugin.json", '--session-start >/dev/null 2>&1; exit 0', '--session-start >/dev/null 2>&1',
        # Since the sh/PowerShell polyglot (#32), sh then reaches the PowerShell half and prints.
        "seen-codex-hook-empty-root-output",
    ),
    "codex-hook-stderr": (
        "plugins/context-raven/.codex-plugin/plugin.json", '--session-start >/dev/null 2>&1; exit 0', '--session-start >/dev/null; exit 0',
        "seen-codex-hook-empty-root-output",
    ),
    "antigravity-hooks-undeclared": (
        "plugins/context-raven/hooks.json", '"context-raven": {', '"context-ravenX": {', "antigravity-hooks-layout",
    ),
    "antigravity-hook-grouped": (
        "plugins/context-raven/hooks.json", '"type": "command",\n        "timeout": 10,', '"matcher": "startup",\n        "type": "command",\n        "timeout": 10,',
        "antigravity-hook-fields",
    ),
    "antigravity-hook-async": (
        "plugins/context-raven/hooks.json", '"timeout": 10,', '"timeout": 10,\n        "async": true,', "antigravity-hook-fields",
    ),
    "antigravity-hook-default-timeout": ("plugins/context-raven/hooks.json", '        "timeout": 10,\n', "", "antigravity-hook-timeout"),
    "antigravity-hook-slow-timeout": ("plugins/context-raven/hooks.json", '"timeout": 10,', '"timeout": 600,', "antigravity-hook-timeout"),
    "antigravity-hook-no-client": ("plugins/context-raven/hooks.json", "env CONTEXT_RAVEN_SEEN_CLIENT=antigravity sh", "env sh", "antigravity-hook-stamp"),
    "antigravity-hook-client-ignored": (
        "status.sh", '[ "${CONTEXT_RAVEN_SEEN_CLIENT:-}" = antigravity ]', '[ "${CONTEXT_RAVEN_SEEN_CLIENT:-}" = never ]',
        "prompt-antigravity-project",
    ),
    "antigravity-hook-prints": ("plugins/context-raven/hooks.json", "auto-watch.sh --hook-input >/dev/null 2>&1", "auto-watch.sh --hook-input", "antigravity-hook-stdout"),
    "antigravity-hook-no-json": ("plugins/context-raven/hooks.json", "echo {} || rem - ; ", "", "antigravity-hook-stdout"),
    "antigravity-hook-runs-rem": (
        "plugins/context-raven/hooks.json", "echo {} || rem - ;", "echo {} && rem - 2>/dev/null;", "antigravity-hook-rem-output",
    ),
    "antigravity-hook-no-input-flag": ("plugins/context-raven/hooks.json", "auto-watch.sh --hook-input", "auto-watch.sh", "antigravity-hook-request"),
    "antigravity-hook-stays-in-plugin": (
        "auto-watch.sh", '&& cd -P -- "$project" || exit 0', '&& : || exit 0', "antigravity-hook-request",
    ),
    "antigravity-hook-bad-input-stays-in-plugin": (
        "auto-watch.sh", '&& cd -P -- "$project" || exit 0', '&& cd -P -- "$project" || :', "antigravity-hook-git-env-no-project",
    ),
    "antigravity-hook-workspace-first": (
        "status.sh", 'if (hook_cwd == "") hook_cwd = hook_workspace', 'if (hook_workspace != "") hook_cwd = hook_workspace',
        "prompt-antigravity-cwd",
    ),
    "antigravity-hook-no-workspace-fallback": (
        "status.sh", '                if (hook_cwd == "") hook_cwd = hook_workspace\n', "", "prompt-antigravity-refresh",
    ),
    "antigravity-hook-relative-cwd": (
        "status.sh", 'if (!string_has_nul && substr(s, 1, 1) == "/" && index(s, "\\n") == 0) {',
        'if (!string_has_nul && index(s, "\\n") == 0) {', "antigravity-hook-workspace-fallback",
    ),
    "antigravity-hook-duplicate-cwd": (
        "status.sh", '                    if (hook_seen[key]++) return 0\n                    child = key == "cwd"', '                    child = key == "cwd"',
        "antigravity-hook-bad-input-stamp",
    ),
    "antigravity-manifest-version": (
        "plugins/context-raven/.antigravity-plugin/plugin.json", f'"version": "{CURRENT_VERSION}"', '"version": "99.99.99"',
        "manifest-versions",
    ),
    "antigravity-hook-symlink-logical": (
        "auto-watch.sh", 'cd -P -- "$project"', 'cd -- "$project"', "antigravity-hook-symlink-dotdot",
    ),
    "antigravity-hook-git-env": (
        "auto-watch.sh", "unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR\n", "", "antigravity-hook-git-env",
    ),
    "antigravity-hook-no-first-record": (
        "auto-watch.sh", '    raven_write_seen "$script_dir" --no-project >/dev/null 2>&1 || :\n', "", "antigravity-hook-agent-writes",
    ),
    "antigravity-hook-record-after-stdin": (
        "auto-watch.sh",
        '    raven_write_seen "$script_dir" --no-project >/dev/null 2>&1 || :\n'
        '    # No usable project: nothing else to do. -P resolves a symlink before a following "..".\n'
        '    project=$(head -c 65536 | raven_json hook-input) && [ -n "$project" ] && cd -P -- "$project" || exit 0\n',
        '    project=$(head -c 65536 | raven_json hook-input)\n'
        '    raven_write_seen "$script_dir" --no-project >/dev/null 2>&1 || :\n'
        '    [ -n "$project" ] && cd -P -- "$project" || exit 0\n',
        "antigravity-hook-open-pipe-record",
    ),
    # The first record may ask Git for a project only from a folder that has none, and that is what these three do.
    "antigravity-hook-first-write-asks-git-from-root": (
        "auto-watch.sh", 'raven_write_seen "$script_dir" --no-project', '(cd / && raven_write_seen "$script_dir")',
        "antigravity-hook-open-pipe-no-git",
    ),
    # From the plugin folder (a Git repository in the test), Git names a project, so the first run already differs.
    "antigravity-hook-first-write-asks-git": (
        "auto-watch.sh", 'raven_write_seen "$script_dir" --no-project', 'raven_write_seen "$script_dir"', "antigravity-hook-activity-count",
    ),
    "antigravity-hook-no-project-flag-ignored": (
        "status.sh", '[ "${2-}" = --no-project ]', '[ "${2-}" = never ]', "antigravity-hook-activity-count",
    ),
    "antigravity-hook-no-cap": (
        "auto-watch.sh", "head -c 65536 | raven_json hook-input", "cat | raven_json hook-input", "antigravity-hook-oversize-stamp",
    ),
    "antigravity-hook-last-workspace": (
        "status.sh", 'else if (hook_workspace == "") hook_workspace = s', "else hook_workspace = s", "antigravity-hook-workspace-first",
    ),
    "antigravity-version-from-claude": (
        "status.sh", "antigravity) manifest=.antigravity-plugin/plugin.json; fallback=plugin.json ;;",
        "antigravity) manifest=.claude-plugin/plugin.json; fallback=plugin.json ;;", "seen-antigravity-native-manifest",
    ),
    "antigravity-version-legacy-first": (
        "status.sh", "antigravity) manifest=.antigravity-plugin/plugin.json; fallback=plugin.json ;;",
        "antigravity) manifest=plugin.json; fallback=.antigravity-plugin/plugin.json ;;", "seen-antigravity-native-manifest",
    ),
    "antigravity-version-legacy-dropped": (
        "status.sh", "antigravity) manifest=.antigravity-plugin/plugin.json; fallback=plugin.json ;;",
        "antigravity) manifest=.antigravity-plugin/plugin.json; fallback=.claude-plugin/plugin.json ;;", "seen-antigravity:",
    ),
    "seen-app-missing-extra-config": (
        "status.sh", 'mkdir -p -- "$1" || exit 1', 'mkdir -p -- "$1" "$1/../extra-config" || exit 1',
        "prompt-extra-files",
    ),
    "encode-spaces": ("watch.sh", 'if (char ~ /^[A-Za-z0-9._~-]$/)', 'if (byte != 32)', "watch-url"),
    "status-no-separator": ("status.sh", 'prefix = root "/"', "prefix = root", "status-sibling"),
    "status-ignore-inactive": (
        "status.sh", "if (!inactive || auto_watch) consider(root)", "consider(root)", "status-inactive expected",
    ),
    "watch-ignore-inactive": (
        "watch.sh", 'status=$(raven_status_main "$dir")',
        'status=$(CONTEXT_RAVEN_AUTO_WATCH_HOOK=1 raven_status_main "$dir")', "watch-inactive-handoff",
    ),
    "status-no-unescape": (
        "status.sh", 'if (c == "u") {', r'if (c == "\"") { result = result "\\" c; continue } if (c == "u") {',
        "status-escaped-quote",
    ),
    "status-logical-path": (
        "status.sh", "CDPATH='' cd -P --", "CDPATH='' cd -L --", "status-canonical",
    ),
    "status-missing-is-empty": (
        "status.sh", "'status=unknown root=' 'Start Context Raven", "'status=not-watched root=' 'Start Context Raven",
        "status-unknown",
    ),
    "watch-allow-root": ("status.sh", '/|"$home"|/net', '"$home"|/net', "watch-refuse root"),
    "watch-allow-home": ("status.sh", '/|"$home"|/net', "/|/net", "watch-refuse home"),
    "watch-always-open": ("watch.sh", 'if ! "$reveal"; then', "if false; then", "watch-suppressed"),
    "watch-request-late": (
        "watch.sh", "if ! handoff; then",
        'if [ -n "$request_file" ]; then mv -- "$request_file" "$request_file.late"; fi\n'
        'handoff\nresult=$?\n'
        'if [ -n "$request_file" ]; then mv -- "$request_file.late" "$request_file"; fi\n'
        'if [ "$result" -ne 0 ]; then',
        "watch-request-before-open",
    ),
    "watch-request-wrong-path": (
        "watch.sh", "RAVEN_REQUEST_PATH=$dir", "RAVEN_REQUEST_PATH=$dir/other", "watch-request-json",
    ),
    "watch-request-no-id": (
        "watch.sh", 'url="$url&request=${request%.json}"', ":", "watch-silent-url",
    ),
    "watch-request-seconds": ("watch.sh", 'createdAt="${seconds}000"', 'createdAt="$seconds"', "watch-request-timestamp"),
    "watch-request-direct-write": (
        "watch.sh", 'mv -f -- "$tmp" "$file"', '(umask 077; cat "$tmp" > "$file")', "watch-request-atomic",
    ),
    "watch-request-public-mode": (
        "watch.sh", 'mv -f -- "$tmp" "$file"', 'chmod 644 "$tmp" && mv -f -- "$tmp" "$file"', "watch-request-mode",
    ),
    "watch-request-id-on-write-failure": (
        "watch.sh", '            url="$url&request=${request%.json}"\n        fi',
        '            url="$url&request=${request%.json}"\n        else\n'
        '            url="$url&request=missing"\n        fi',
        "watch-write-failure",
    ),
    "watch-request-without-app": (
        "watch.sh", "'status=app-missing '*|", "", "watch-app-missing",
    ),
    "watch-request-for-watched": (
        "watch.sh", "'status=app-missing '*|'status=watched '*|'status=inside '*) ;;",
        "'status=app-missing '*|'status=inside '*) ;;", "watch-reveal-watched",
    ),
    "watch-request-for-inside": (
        "watch.sh", "'status=app-missing '*|'status=watched '*|'status=inside '*) ;;",
        "'status=app-missing '*|'status=watched '*) ;;", "watch-reveal-inside",
    ),
    "watch-request-leaked-on-handoff-failure": (
        "watch.sh", '    if [ -n "$request_file" ]; then rm -f -- "$request_file" 2>/dev/null || :; fi', "",
        "watch-failed-handoff-request",
    ),
    "watch-request-cached-lookup": (
        "watch.sh", 'status=$(raven_status_main "$dir")', 'status=$(raven_status_main --cached "$dir")',
        "watch-custom-location-id",
    ),
    "watch-cached-lookup-comment": (
        "watch.sh", "# The cached lookup would wrongly report the app missing outside the standard folders and skip the request.",
        "# The cached lookup only checks standard bundle locations on macOS.", "watch-cached-lookup-comment",
    ),
    "skill-open-command": (
        "plugins/context-raven/skills/context-raven/SKILL.md",
        "The open commands hand the file directly to Context Raven.",
        "The View row opens Markdown, HTML and extensions in the app's `opens` list.", "skill-open-command",
    ),
    "open-wrong-app": ("open.sh", 'open -a "$raven_app" "$file"', 'open "$file"', "open-file-args"),
    "feedback-no-consent": ("feedback.sh", 'if ! "$confirmed"; then', "if false; then", "feedback-before-consent-requests"),
    "feedback-file-message": ("feedback.sh", '--form-string "message=$message"', '--form "message=$message"', "feedback-message"),
    "feedback-wrong-success-exit": ("feedback.sh", '200) "$server_success" ;;', "200) false ;;", "feedback-success-exit"),
    "feedback-retry": ("feedback.sh", "--retry 0", "--retry 1 --retry-delay 1", "feedback-429-request-count"),
    "feedback-no-limits": ("feedback.sh", '[ "$total_bytes" -le 10485760 ]', "true", "feedback-image-size"),
    "auto-opt-in": (
        "auto-watch.sh", '[ ! -f "$config/no-auto-watch" ] || exit 0',
        '[ ! -f "$config/no-auto-watch" ] || exit 0\n'
        'if [ ! -e "$asked" ] && [ ! -f "$config/auto-watch" ]; then exit 0; fi', "auto-default",
    ),
    "auto-ignore-opt-out": ("auto-watch.sh", '[ ! -f "$config/no-auto-watch" ] || exit 0', ":", "auto-opt-out"),
    "auto-subdir": ("auto-watch.sh", '[ "$root" = "$dir" ] || exit 0', ":", "auto-subdir"),
    "auto-allow-linked-worktree": (
        "auto-watch.sh", '[ "$git_dir" = "$common_dir" ] || exit 0', ":", "auto-linked-worktree",
    ),
    "auto-compare-relative-git-dirs": (
        "status.sh", '    git_dir=$(raven_dir "$1")\n}', '    git_dir=$1\n}', "auto-legacy-off",
    ),
    "auto-allow-old-version": (
        "auto-watch.sh", "supported = $1 > 0", "supported = $3 == 14 || $1 > 0", "auto-old-version",
    ),
    "auto-allow-prerelease": (
        "auto-watch.sh", r'$3 == 15 && $0 !~ /^[0-9]+\.[0-9]+\.[0-9]+-/', "$3 == 15", "auto-old-version",
    ),
    "auto-allow-unknown-version": (
        "auto-watch.sh", "NR != 1 || !supported", 'NR != 1 || (!supported && $0 != "unknown")', "auto-unknown-version",
    ),
    "auto-skip-legacy-opt-out": (
        "auto-watch.sh", '[ ! -f "$config/auto-watch" ] && [ ! -f "$migrated" ]', "false", "auto-legacy-off",
    ),
    "auto-drop-legacy-opt-out-write": (
        "auto-watch.sh", ': > "$config/no-auto-watch"', ":", "auto-legacy-off marker missing",
    ),
    "auto-ignore-legacy-opt-in": (
        "auto-watch.sh", '[ ! -f "$config/auto-watch" ] && [ ! -f "$migrated" ]',
        '[ ! -f "$migrated" ]', "auto-legacy-on",
    ),
    "auto-repeat-legacy-migration": (
        "auto-watch.sh", '        (umask 077; touch "$migrated")', "        :", "auto-legacy-reenabled",
    ),
    "auto-migrate-without-lock": (
        "auto-watch.sh", "if legacy_opt_out; then\n    lock_asked", "if legacy_opt_out; then\n    :", "auto-legacy-lock",
    ),
    "auto-migrate-fresh-ledger": (
        "auto-watch.sh", '[ -f "$migrated" ] || (umask 077; touch "$migrated") || exit 0', ":",
        "auto-fresh-repeat was opted out",
    ),
    "auto-enable-lose-legacy-opt-in": (
        "plugins/context-raven/skills/context-raven/SKILL.md",
        'touch "$config/auto-watch" && rm -f "$config/no-auto-watch" # Enable auto-watch',
        'rm -f "$config/no-auto-watch" # Enable auto-watch', "auto-enable-before-migration",
    ),
    "auto-no-asked": ("auto-watch.sh", 'if [ -e "$asked" ]; then', "if false; then", "auto-inactive-not-listed-output"),
    "auto-watch-inactive-mirror": (
        "auto-watch.sh", 'status=$(CONTEXT_RAVEN_AUTO_WATCH_HOOK=1 raven_status_main "$dir")',
        'status=$(raven_status_main "$dir")', "auto-inactive-mirror expected",
    ),
    "auto-inactive-ignore-list": (
        "auto-watch.sh", 'raven_inactive_removed "$dir" || exit 0; append=false',
        'exit 0', "auto-inactive-readd expected",
    ),
    "auto-inactive-allow-unlisted": (
        "auto-watch.sh", 'raven_inactive_removed "$dir" || exit 0; append=false',
        'append=false', "auto-inactive-not-listed-output",
    ),
    "auto-watch-temp": ("auto-watch.sh", '"$temp_root"/*) exit 0 ;;', '"$temp_root"/*) ;;', "auto-temp"),
    "auto-diagnostic-ignored": (
        "auto-watch.sh", 'if [ ! -f "$config/auto-watch-diagnostic" ]; then', "if true; then", "auto-temp-diagnostic",
    ),
    "auto-diagnostic-overrides-opt-out": (
        "auto-watch.sh", '[ ! -f "$config/no-auto-watch" ] || exit 0',
        '[ ! -f "$config/no-auto-watch" ] || [ -f "$config/auto-watch-diagnostic" ] || exit 0', "auto-diagnostic-opt-out",
    ),
    "hook-force-bash": (
        "plugins/context-raven/hooks/hooks.json", '"matcher": "startup",\n        "hooks": [\n          {\n            "type": "command",',
        '"matcher": "startup",\n        "hooks": [\n          {\n            "type": "command", "shell": "bash",', "hook-default-shell",
    ),
    "manifest-version": (
        "plugins/context-raven/.codex-plugin/plugin.json", f'"version": "{CURRENT_VERSION}"',
        '"version": "99.99.99"', "manifest-versions",
    ),
    "mod-mirror-location": (
        "plugins/context-raven/hooks/register.tsx", "const MIRROR_FILE = 'watched-folders.json'",
        "const MIRROR_FILE = 'watched.json'", "mirror-location register.tsx",
    ),
    "status-no-marker": ("status.sh", "        raven_app_marker write || :", "        :", "status-marker-write"),
    "status-ignore-marker": (
        "status.sh", 'if "$cached" && raven_app_marker present; then lookup=--cached; fi', ":", "status-uses-marker-mtime",
    ),
    "status-trust-stale-marker": (
        "status.sh", 'if ! raven_app_installed "$lookup"; then',
        'if [ -z "$lookup" ] && ! raven_app_installed "$lookup"; then', "status-stale-marker",
    ),
    "status-keep-stale-marker": (
        "status.sh", "        raven_app_marker remove || :", "        :", "status-stale-marker-removal",
    ),
    "open-keep-marker": ("open.sh", "    raven_app_marker remove || :", "    :", "open-marker-remove"),
    "watch-keep-marker": ("watch.sh", "    raven_app_marker remove || :", "    :", "watch-marker-remove"),
    "install-no-consent": (
        "install.sh", '[ "$#" -eq 1 ] && [ "$1" = --yes ] || refuse consent', ":", "install-consent",
    ),
    "install-no-checksum": (
        "install.sh", '[ "${actual_sha%% *}" = "$expected_sha" ] || refuse checksum', ":", "install-checksum",
    ),
    "install-no-size": ("install.sh", '[ "$actual_size" = "$expected_size" ] || refuse size', ":", "install-size"),
    "install-lookalike-host": (
        "install.sh", "allowed_url() {", 'allowed_url() {\n    case "$1" in https://downloads.contextraven.com*) return 0 ;; esac',
        "install-lookalike",
    ),
    "install-embedded-host": (
        "install.sh", "allowed_url() {", 'allowed_url() {\n    case "$1" in https://*"$download_root"*) return 0 ;; esac',
        "install-embedded",
    ),
    "install-allow-traversal": ("install.sh", "|*/../*|*/./*", "", "install-traversal"),
    "install-file-without-test": (
        "install.sh", 'file:///*) [ "${CONTEXT_RAVEN_TEST:-}" = 1 ] ;;', "file:///*) return 0 ;;", "install-local-manifest",
    ),
    "install-file-artifact-without-test": (
        "install.sh", 'allowed_url "$url" || refuse host',
        'allowed_url "$url" || case "$url" in file:///*) : ;; *) refuse host ;; esac', "install-local-artifact",
    ),
    "install-allow-intel": ("install.sh", "Darwin:arm64|Darwin:aarch64", "Darwin:*", "install-unsupported-Darwin"),
    "install-allow-linux": ("install.sh", "Darwin:arm64|Darwin:aarch64", "Darwin:arm64|Darwin:aarch64|Linux:*", "install-unsupported-Linux"),
    "install-optional-version": (
        "status.sh", ' || !("artifact-version" in manifest)', "", "install-missing",
    ),
    "install-string-size": (
        "status.sh", 'if (scope == "artifact-size") {',
        'if (scope == "artifact-size") { if (c == "\\"") { manifest[scope] = string_value(); return !invalid }',
        "install-wrong-type",
    ),
    "install-duplicate-field": (
        "status.sh", 'if (child != "" && (mode == "installer-manifest" || mode == "plugin-manifest") && seen[child]++) return 0', "",
        "install-duplicate",
    ),
    "install-no-codesign": (
        "install.sh", 'codesign --verify --deep --strict "-R=$signing_requirement" "$copied" >/dev/null 2>&1',
        "true", "install-codesign-refused",
    ),
    "install-no-signing-requirement": (
        "install.sh", ' "-R=$signing_requirement"', "", "install-wrong-team-refused",
    ),
    "install-no-team-id": (
        "install.sh", r' and certificate leaf[subject.OU] = \"$team_id\"', "", "install-wrong-team-refused",
    ),
    "install-no-bundle-id": (
        "install.sh", r' and identifier \"$bundle_id\"', "", "install-wrong-identifier-refused",
    ),
    "install-no-developer-id-intermediate": (
        "install.sh", " and certificate 1[field.1.2.840.113635.100.6.2.6] exists", "", "install-wrong-intermediate-refused",
    ),
    "install-no-developer-id-leaf": (
        "install.sh", " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists", "", "install-wrong-leaf-refused",
    ),
    "install-no-spctl": (
        "install.sh", 'spctl --assess --type execute "$copied" >/dev/null 2>&1', "true", "install-spctl-refused",
    ),
    "install-no-refusal-detach": (
        "install.sh", 'if "$attached" && detach; then attached=false; fi', ":", "install-codesign-detach",
    ),
    "install-no-replace-rollback": (
        "install.sh", 'if ! "$installed"; then', "if false; then", "install-nested-cleaned",
    ),
    "install-delete-competing-target": (
        "install.sh", '                    moved="$target/$raven_app.app"',
        '                    rm -rf "$target"\n                    moved="$target/$raven_app.app"', "install-nested-preserved",
    ),
    "install-restore-into-occupied-target": (
        "install.sh", '{ [ -e "$target" ] || [ -L "$target" ] || ! mv -h "$staging/previous.app" "$target"; }',
        '! mv -h "$staging/previous.app" "$target"', "install-nested-recovery",
    ),
    "install-accept-nested-move": (
        "install.sh", ' && [ ! -e "$target/$raven_app.app" ]', "", "install-nested-refused",
    ),
    "install-accept-missing-contents": (
        "install.sh", '[ -d "$target/Contents" ] && ', "", "install-missing-contents-refused",
    ),
    "install-rollback-launch-failure": (
        "install.sh", "installed=true", 'open -a "$target" >/dev/null 2>&1 || refuse launch\ninstalled=true',
        "install-launch-failed-result",
    ),
    "install-hide-backup-path": (
        "install.sh", 'if [ -d "$stage_path/previous.app" ]; then', "if false; then", "install-abandoned-recovery-path",
    ),
    "install-hide-staging-instructions": (
        "install.sh", "If no installer is running: Remove the folder %s and try again.",
        "Staging directory %s", "install-abandoned-remove-instructions",
    ),
    "install-delete-interrupted-staging": (
        "install.sh", "            printf 'If no installer is running:",
        '            rm -rf "$stage_path"\n            printf \'If no installer is running:', "install-abandoned-preserved",
    ),
    "install-no-marker": ("install.sh", "raven_app_marker write || :", ":", "install-launch-failed-marker"),
    "install-no-manifest-cap": (
        "install.sh", '"$work/downloads.json" 65536 ||', '"$work/downloads.json" 131072 ||', "install-manifest-limit",
    ),
    "install-no-artifact-cap": (
        "install.sh", '"$work/installer.dmg" "$expected_size" ||',
        '"$work/installer.dmg" "$((expected_size + 1))" ||', "install-artifact-limit",
    ),
    "install-no-connect-timeout": ("install.sh", "--connect-timeout 10 ", "", "install-download-options"),
    "install-no-transfer-timeout": ("install.sh", "--max-time 120 ", "", "install-download-options"),
    "install-use-curl-config": ("install.sh", "curl -q ", "curl ", "install-download-options"),
    "install-allow-http": ("install.sh", "protocol='=https'", "protocol='=http,https'", "install-download-options"),
    "install-follow-redirects": ("install.sh", "curl -q ", "curl -q --location ", "install-download-options"),
    "install-no-user-directory": (
        "install.sh", 'if [ ! -d "$install_dir" ] || [ ! -w "$install_dir" ]; then',
        "if false; then", "install-permission-fallback",
    ),
    "install-download-before-permission": (
        "install.sh", 'mkdir -p "$install_dir" 2>/dev/null || refuse permission',
        'mkdir -p "$install_dir" 2>/dev/null || { fetch "$manifest_url" /dev/null 65536; refuse permission; }',
        "install-permission-before-download",
    ),
    "skill-ignore-decline-on-review": (
        "plugins/context-raven/skills/context-raven/SKILL.md", "or watch a folder in Context Raven, give any file path and stop here.",
        "or watch a folder in Context Raven, offer installation again.", "install-decline-review",
    ),
    "skill-skip-decline-marker": (
        "plugins/context-raven/skills/context-raven/SKILL.md", ' && touch "$declined"', "", "install-decline-write",
    ),
    "skill-keep-decline-marker": (
        "plugins/context-raven/skills/context-raven/SKILL.md", '`rm -f "$declined"`', "`:`", "install-decline-clear",
    ),
    "skill-handoff-after-decline": (
        "plugins/context-raven/skills/context-raven/SKILL.md", "and stop the requested action before any handoff.",
        "and proceed with the handoff.", "install-decline-stop",
    ),
    "skill-clear-decline-before-consent": (
        "plugins/context-raven/skills/context-raven/SKILL.md", "After an explicit yes, clear the decline marker",
        "Before asking, clear the decline marker", "install-decline-after-consent",
    ),
    "skill-short-installer-timeout": (
        "plugins/context-raven/skills/context-raven/SKILL.md", "10-minute tool timeout", "default tool timeout", "install-tool-timeout",
    ),
    "skill-parallel-installers": (
        "plugins/context-raven/skills/context-raven/SKILL.md", "Never run two installers in parallel.",
        "Installers can run in parallel.", "install-no-parallel",
    ),
    "skill-no-escalation": (
        "plugins/context-raven/skills/context-raven/SKILL.md", "blocks it, ask the user to approve running the installer outside the sandbox.",
        "blocks it, stop.", "install-codex-escalation",
    ),
    "skill-trust-cached-missing": (
        "plugins/context-raven/skills/context-raven/SKILL.md", "on macOS, check once without `--cached`",
        "on macOS, use the cached result", "install-confirm-cached-missing",
    ),
}

REGISTER = "plugins/context-raven/hooks/register.tsx"
OPENS_RULE = "  return extension !== undefined && (mirror?.opens?.includes(extension) ?? false)"
ROUTE_OFF = "  const off = mirror?.kinds && location ? await readOff($, location, platform) : []"
ROUTE_RETURN = "  return opensInRaven(real, mirror, off)"
ROUTE_LEGACY = "  if (isMarkdown(real) || (platform !== 'macos' && platform !== 'windows')) return opensInRaven(real, undefined)"
MOD_MUTATIONS = {
    "view-linux-documents-to-default": (
        REGISTER, ROUTE_LEGACY, "  if (platform === 'linux') return false\n" + ROUTE_LEGACY,
        "Linux clicks hand Markdown and HTML to open.sh",
    ),
    "view-linux-html-to-default": (
        REGISTER, ROUTE_LEGACY, "  if (platform === 'linux') return isMarkdown(real)\n" + ROUTE_LEGACY,
        "Linux clicks hand Markdown and HTML to open.sh",
    ),
    "view-empty-kinds-as-modern": (
        REGISTER, "if (kinds.length > 0 && kinds.every", "if (kinds.every",
        "an empty kinds map keeps legacy HTML routing",
    ),
    "view-listed-inside": (REGISTER, OPENS_RULE, "  return false", "an extension the app opens, inside a watched folder"),
    "view-require-folder": (
        REGISTER, OPENS_RULE,
        "  if (!path.startsWith('/r/docs/') && !path.startsWith('/r/shared/')) return false\n" + OPENS_RULE,
        "a listed extension outside every watched folder opens in Context Raven",
    ),
    "view-reject-bad-folder": (
        REGISTER, "  const parsed: Mirror = {}",
        "  const { folders } = json as { folders?: unknown }\n"
        "  if (!Array.isArray(folders) || folders.some(folder => typeof folder?.path !== 'string')) return undefined\n"
        "  const parsed: Mirror = {}",
        "a malformed folder entry leaves routing by opens intact",
    ),
    "view-assume-opens-for-old-mirror": (
        REGISTER, OPENS_RULE, OPENS_RULE.replace("?? false", "?? (mirror !== undefined)"),
        "a mirror without `opens` (an older app) sends a PNG to the default app",
    ),
    "view-assume-opens-without-mirror": (
        REGISTER, OPENS_RULE, OPENS_RULE.replace("?? false", "?? (mirror === undefined)"),
        "a mirror that is absent keeps the default app for a PNG",
    ),
    "view-accept-unlisted": (
        REGISTER, OPENS_RULE, "  return extension !== undefined && mirror?.opens !== undefined",
        "an extension the app does not list goes to the default app",
    ),
    "view-send-documents-to-default": (
        REGISTER, "  if (isMarkdown(path)) return true", "  if (isMarkdown(path)) return false",
        "a legacy mirror ignores all off settings",
    ),
    "view-skip-preference-read": (
        REGISTER, ROUTE_OFF, "  const off: string[] = []",
        "the click reads the current preference beside the overridden mirror",
    ),
    "view-ignore-off": (
        REGISTER, ROUTE_RETURN, "  return opensInRaven(real, mirror)",
        "the click reads the current preference beside the overridden mirror",
    ),
    "view-html-unconditional": (
        REGISTER, "  if (!mirror?.kinds && /\\.html?$/i.test(path)) return true",
        "  if (/\\.html?$/i.test(path)) return true",
        "HTML follows its switch and Markdown stays in Context Raven",
    ),
    "view-markdown-follows-html": (
        REGISTER, "  if (isMarkdown(real) || (platform !== 'macos' && platform !== 'windows'))",
        "  if (isMarkdown(real)) return routeToRaven($, real + '.html', platform)\n"
        "  if (platform !== 'macos' && platform !== 'windows')",
        "HTML follows its switch and Markdown stays in Context Raven",
    ),
    "view-apply-off-without-kinds": (
        REGISTER, ROUTE_OFF,
        "  const off = location ? await readOff($, location, platform) : []\n"
        "  if (!mirror?.kinds && off.includes('html') && /\\.html?$/i.test(real)) return false",
        "a legacy mirror ignores all off settings",
    ),
    "view-missing-preferences-off": (
        REGISTER, "  } catch {\n    // Missing or unreadable preferences leave every kind on.",
        "  } catch (error) {\n    if (!(error instanceof SyntaxError)) return ['images']",
        "missing preferences keep images on",
    ),
    "view-malformed-preferences-off": (
        REGISTER, "  } catch {\n    // Missing or unreadable preferences leave every kind on.",
        "  } catch (error) {\n    if (error instanceof SyntaxError) return ['images']",
        "malformed preferences keep images on",
    ),
    "view-accept-other-version": (
        REGISTER, "preferences?.version === 1 && Array.isArray(preferences.off)",
        "Array.isArray(preferences?.off)",
        "another preference version keeps images on",
    ),
    "view-accept-malformed-off": (
        REGISTER, " && preferences.off.every((id: unknown) => typeof id === 'string')", "",
        "a malformed off array keeps images on",
    ),
    "view-unknown-off-uses-first-kind": (
        REGISTER, ROUTE_RETURN,
        "  const ids = Object.keys(mirror?.kinds ?? {})\n"
        "  return opensInRaven(real, mirror, off.map(id => ids.includes(id) ? id : ids[0] ?? id))",
        "an unknown off id leaves all kinds on",
    ),
    "view-ignore-audio-yaml-off": (
        REGISTER, ROUTE_RETURN,
        "  return opensInRaven(real, mirror, off.filter(id => id !== 'video-audio' && id !== 'yaml-json'))",
        "audio and YAML follow the app kind mapping",
    ),
    "view-ignore-yaml-json-opens": (
        REGISTER, ROUTE_RETURN,
        "  return opensInRaven(real, mirror && { ...mirror, opens: mirror.opens?.filter(ext => !['yaml','yml','json'].includes(ext)) }, off)",
        "enabled YAML and JSON go to Context Raven",
    ),
    "view-windows-ignore-off": (
        REGISTER, ROUTE_RETURN, "  return opensInRaven(real, mirror, platform === 'windows' ? [] : off)",
        "on Windows APPDATA provides both files and each click uses the current preference",
    ),
}

PREFERENCES = "open-preferences.sh"
PREFS_MIRROR_READ = 'kinds=$(raven_json open-kinds 2>/dev/null < "$mirror")'
PREFS_READ = 'raven_json open-preferences "${1-}" 2>/dev/null < "$preferences" && return 0'
PREFS_FALLBACK_UPDATE = r"""json=$(printf '%s\n' '{"version":1,"off":[]}' |
            RAVEN_OPEN_KINDS=$kinds RAVEN_OPEN_STATE=$2 raven_json open-preferences "$1")"""
PREFS_RENAME = '        mv -f -- "$tmp" "$preferences"'
PREFS_VERSION_ERROR = r"""3) printf '%s\n' 'Update the Context Raven plugin to change file-opening settings.' >&2; exit 1 ;;"""
PREFS_READ_ERROR = r"""*) printf 'Could not read file-opening settings. Remove %s to reset them.\n' "$preferences" >&2; exit 1 ;;"""
PREFS_CLEAR = r"""printf '%s\n' '{"version":1,"off":[]}' > "$preferences"; """
PREFS_DUPLICATE_KEY_GUARD = 'if (seen[key]++) return 0'
MUTATIONS.update({
    "preferences-allow-duplicate-off-on-update": (
        "status.sh", PREFS_DUPLICATE_KEY_GUARD,
        'if (seen[key]++ && (key != "off" || ENVIRON["RAVEN_OPEN_STATE"] == "")) return 0',
        "preferences-duplicate-off-update-exit",
    ),
    "preferences-allow-duplicate-off-on-list": (
        "status.sh", PREFS_DUPLICATE_KEY_GUARD,
        'if (seen[key]++ && (key != "off" || ENVIRON["RAVEN_OPEN_STATE"] != "")) return 0',
        "preferences-duplicate-off-list",
    ),
    "preferences-allow-duplicate-version-on-update": (
        "status.sh", PREFS_DUPLICATE_KEY_GUARD,
        'if (seen[key]++ && (key != "version" || ENVIRON["RAVEN_OPEN_STATE"] == "")) return 0',
        "preferences-duplicate-version-update-exit",
    ),
    "preferences-allow-duplicate-version-on-list": (
        "status.sh", PREFS_DUPLICATE_KEY_GUARD,
        'if (seen[key]++ && (key != "version" || ENVIRON["RAVEN_OPEN_STATE"] != "")) return 0',
        "preferences-duplicate-version-list",
    ),
    "preferences-reject-nested-keys": (
        "status.sh", 'if (scope == "open-preferences" && !string_has_nul',
        'if (mode == "open-preferences" && !string_has_nul',
        "preferences-ignore-nested-keys",
    ),
    "preferences-accept-empty-kinds": (
        PREFERENCES, PREFS_MIRROR_READ,
        """kinds=$(sed 's/"kinds":{}/"kinds":{"html":["html"]}/' "$mirror" | raven_json open-kinds 2>/dev/null)""",
        "preferences-empty-kinds-exit",
    ),
    "preferences-overwrite-other-version": (
        PREFERENCES, PREFS_VERSION_ERROR, "3) " + PREFS_FALLBACK_UPDATE + " ;;",
        "preferences-version-update-exit",
    ),
    "preferences-overwrite-unreadable": (
        PREFERENCES, PREFS_READ_ERROR, "*) " + PREFS_FALLBACK_UPDATE + " ;;",
        "preferences-unreadable-update-exit",
    ),
    "preferences-clear-other-version-on-error": (
        PREFERENCES, PREFS_VERSION_ERROR, PREFS_VERSION_ERROR.replace("exit 1", PREFS_CLEAR + "exit 1"),
        "preferences-version-update-keeps-bytes",
    ),
    "preferences-clear-unreadable-on-error": (
        PREFERENCES, PREFS_READ_ERROR, PREFS_READ_ERROR.replace("exit 1", PREFS_CLEAR + "exit 1"),
        "preferences-unreadable-update-keeps-bytes",
    ),
    "preferences-drop-directory-guard": (
        PREFERENCES, '        [ ! -d "$preferences" ] || exit 1', '        :', "preferences-directory-exit",
    ),
    "preferences-read-existing-directory-as-missing": (
        PREFERENCES, 'elif [ -e "$preferences" ] || [ -L "$preferences" ]; then\n        read_status=1',
        'elif [ -e "$preferences" ] || [ -L "$preferences" ]; then\n        read_status=0',
        "preferences-existing-directory-message",
    ),
    "preferences-leak-save-stderr": (
        PREFERENCES, '    ) 2>/dev/null; then', '    ); then', "preferences-readonly-message",
    ),
    "preferences-skip-first-save": (
        PREFERENCES, PREFS_RENAME, '        [ ! -e "$preferences" ] || mv -f -- "$tmp" "$preferences"',
        "preferences-first-update",
    ),
    "preferences-no-mirror-diagnostic": (
        PREFERENCES, 'if [ ! -f "$mirror" ]; then', 'if false; then', "preferences-no-mirror-message",
    ),
    "preferences-write-without-mirror": (
        PREFERENCES, 'if [ ! -f "$mirror" ]; then',
        'if [ ! -f "$mirror" ]; then\n    touch "$(dirname -- "$mirror")/open-preferences.json"',
        "preferences-no-mirror-no-write",
    ),
    "preferences-allow-legacy-mirror": (
        PREFERENCES, '    exit 1\n}\npreferences=', '    kinds=images\n}\npreferences=', "preferences-legacy-exit",
    ),
    "preferences-write-with-legacy-mirror": (
        PREFERENCES, '    exit 1\n}\npreferences=',
        '    touch "$(dirname -- "$mirror")/open-preferences.json"\n    exit 1\n}\npreferences=',
        "preferences-legacy-no-write",
    ),
    "preferences-missing-off": (
        PREFERENCES, """    printf '%s\\n' '{"version":1,"off":[]}' |""",
        """    printf '%s\\n' '{"version":1,"off":["images"]}' |""", "preferences-missing",
    ),
    "preferences-malformed-off": (
        PREFERENCES, '        RAVEN_OPEN_KINDS=$kinds RAVEN_OPEN_STATE=${2-} ' + PREFS_READ,
        '        sed \'s/,}/}/g\' "$preferences" |\n'
        '            RAVEN_OPEN_KINDS=$kinds RAVEN_OPEN_STATE=${2-} ' + PREFS_READ.replace(' < "$preferences"', ''),
        "preferences-malformed",
    ),
    "preferences-accept-nonstring-off": (
        "status.sh", '                bad_off = 1', '                bad_off = 0', "preferences-malformed-off",
    ),
    "preferences-ignore-version": (
        "status.sh", '                if (has_preference_version && !has_version) exit 3\n'
        '                if (!has_version || !has_off || bad_off) exit 1',
        '                if (!has_off || bad_off) exit 1', "preferences-version",
    ),
    "preferences-allow-unknown-kind": (
        PREFERENCES, ' || ! known_kind "$1"; then', '; then', "preferences-unknown-exit",
    ),
    "preferences-allow-invalid-state": (
        PREFERENCES, ' || { [ "$2" != on ] && [ "$2" != off ]; }', '', "preferences-invalid-state",
    ),
    "preferences-allow-extra-arguments": (
        PREFERENCES, 'if [ "$#" -ne 2 ] ||', 'if [ "$#" -gt 3 ] ||', "preferences-arity",
    ),
    "preferences-write-on-list": (
        PREFERENCES, '\nfi\nread_preferences\n',
        '\nfi\nif [ ! -e "$preferences" ]; then printf \'%s\\n\' \'{"version":1,"off":[]}\' > "$preferences"; fi\n'
        'read_preferences\n', "preferences-list-no-write",
    ),
    "preferences-write-on-invalid-input": (
        PREFERENCES, '        exit 2',
        '        printf \'%s\\n\' \'{"version":1,"off":[]}\' > "$preferences"\n        exit 2',
        "preferences-invalid-no-write",
    ),
    "preferences-drop-unknown-ids": (
        PREFERENCES, 'json=$(read_preferences "$1" "$2")',
        """json=$(printf '%s\\n' '{"version":1,"off":[]}' | RAVEN_OPEN_STATE=$2 raven_json open-preferences "$1")""",
        "preferences-version-update-exit",
    ),
    "preferences-skip-saving": (
        PREFERENCES, PREFS_RENAME, '        :', "preferences-off-result",
    ),
    "preferences-write-directly": (
        PREFERENCES, PREFS_RENAME, '        cat "$tmp" > "$preferences"', "preferences-staged",
    ),
    "preferences-append-duplicates": (
        "status.sh", 'if (state == "off" && !disabled[key]) {', 'if (state == "off") {', "preferences-no-duplicate",
    ),
    "preferences-ignore-rename-failure": (
        PREFERENCES, PREFS_RENAME, PREFS_RENAME + " || :",
        "preferences-rename-failure",
    ),
    "preferences-damage-prior-on-rename-failure": (
        PREFERENCES, '        printf \'%s\\n\' \'Could not save file-opening settings.\'',
        '        printf \'%s\\n\' \'{"version":1,"off":[]}\' > "$preferences"\n'
        '        printf \'%s\\n\' \'Could not save file-opening settings.\'',
        "preferences-failed-write-keeps-prior",
    ),
    "preferences-leave-failed-stage": (
        PREFERENCES, """        trap 'rm -f -- "$tmp"' 0""", "", "preferences-failed-write-cleans-stage",
    ),
    "preferences-ignore-on": (
        PREFERENCES, 'json=$(read_preferences "$1" "$2")', 'json=$(read_preferences "$1" off)', "preferences-on-result",
    ),
    "preferences-drop-unknown-ids-on-enable": (
        PREFERENCES, '    json=$(read_preferences "$1" "$2") || case $? in',
        '    json=$(if [ "$2" = on ]; then printf \'%s\\n\' \'{"version":1,"off":[]}\'; else read_preferences "$1" "$2"; fi) || case $? in',
        "preferences-on-preserves-unknown",
    ),
    "preferences-ignore-new-mirror-kind": (
        PREFERENCES, '    printf \'%s\\n\' "$kinds" | grep -Fxqe "$1"',
        '    case "$1" in html|images|video-audio|yaml-json) return 0 ;; *) return 1 ;; esac',
        "preferences-mirror-defined-kind",
    ),
    "preferences-skip-help": (
        PREFERENCES, '[ "$1" = --help ]', '[ "$1" = --no-help ]', "help-open-preferences.sh",
    ),
})

WINDOWS_PREFS_READ = '$record = Read-OpenJson $preferences -RejectDuplicatePreferenceKeys'
WINDOWS_MUTATIONS = {
    "windows-policy-codex-prompt": (
        "plugins/context-raven/.codex-plugin/plugin.json", r'Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force *> $null\n', '', "windows-prompt-output",
    ),
    "windows-policy-codex-session": (
        "plugins/context-raven/.codex-plugin/plugin.json", '-ExecutionPolicy Bypass -File', '-File', "windows-codex-hook-exists",
    ),
    "windows-policy-claude-ps-prompt": (
        "plugins/context-raven/hooks/hooks.json", 'Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force', '', "windows-prompt-exit",
    ),
    "windows-policy-claude-ps-session": (
        "plugins/context-raven/hooks/hooks.json", 'Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force', '', "windows-prompt-exit",
    ),
    "windows-policy-claude-sh-prompt": (
        "plugins/context-raven/hooks/hooks.json", '-ExecutionPolicy Bypass -File', '-File', "windows-policy-claude-sh-prompt",
    ),
    "windows-policy-claude-sh-session": (
        "plugins/context-raven/hooks/hooks.json", '-ExecutionPolicy Bypass -File', '-File', "windows-policy-claude-sh-session-exists",
    ),
    "windows-antigravity-hook-sh-only": (
        "plugins/context-raven/hooks.json", "echo {} || rem - ; ", "", "windows-antigravity-hook-stderr-SessionStart",
    ),
    "windows-prompt-nested": (
        "plugins/context-raven/.codex-plugin/plugin.json",
        r'& \"$env:PLUGIN_ROOT/skills/context-raven/scripts/status.ps1\" --prompt',
        r'powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"$env:PLUGIN_ROOT/skills/context-raven/scripts/status.ps1\" --prompt',
        "windows-prompt-in-process",
    ),
    "windows-prompt-no-throttle": (
        "status.ps1", "if ($previous -is [long] -and", "if ($false -and", "windows-prompt-hour",
    ),
    "windows-prompt-agent-never": (
        "status.ps1", "!$Prompt -or (Test-RavenAgentRecordDue", "!$Prompt -and (Test-RavenAgentRecordDue",
        "windows-prompt-agent-missing",
    ),
    "windows-prompt-agent-string-compare": (
        "status.ps1", "return [double] $left[$i] -lt [double] $right[$i]", "return $left[$i] -clt $right[$i]",
        "windows-prompt-agent-numeric",
    ),
    "windows-prompt-agent-no-guard": (
        "status.ps1", "return [double] $left[$i] -lt [double] $right[$i]", "return $true", "windows-prompt-agent-higher",
    ),
    "windows-prompt-agent-blank-kept": (
        "status.ps1", "[string]::IsNullOrWhiteSpace($recorded)", "!$recorded", "windows-prompt-agent-blank",
    ),
    "windows-prompt-agent-no-size-limit": (
        "status.ps1", "if ([IO.FileInfo]::new($File).Length -gt 16384) { return $true }", "",
        "windows-prompt-agent-oversized",
    ),
    "windows-prompt-activity-no-size-limit": (
        "status.ps1", " -and [IO.FileInfo]::new($file).Length -le 16384", "", "windows-prompt-activity-oversized",
    ),
    "windows-prompt-no-future-bound": (
        "status.ps1", " -and $previous -le $lastSeen", "", "windows-prompt-future",
    ),
    "windows-preferences-allow-duplicate-keys-on-update": (
        "open-preferences.ps1", WINDOWS_PREFS_READ,
        '$record = Read-OpenJson $preferences -RejectDuplicatePreferenceKeys:(!$requested)',
        "windows-preferences-duplicate-off-update-exit",
    ),
    "windows-preferences-allow-duplicate-keys-on-list": (
        "open-preferences.ps1", WINDOWS_PREFS_READ,
        '$record = Read-OpenJson $preferences -RejectDuplicatePreferenceKeys:([bool] $requested)',
        "windows-preferences-duplicate-off-list",
    ),
    "windows-preferences-accept-empty-kinds": (
        "open-preferences.ps1", "if (!$kinds.Count) { throw 'Kinds are unavailable.' }",
        "if (!$kinds.Count) { $kinds = @('html') }",
        "windows-preferences-empty-kinds-exit",
    ),
    "windows-preferences-overwrite-other-version": (
        "open-preferences.ps1", "    if ($readFailure -eq 'version') {", "    if ($false) {",
        "windows-preferences-version-update-exit",
    ),
    "windows-preferences-overwrite-unreadable": (
        "open-preferences.ps1", "    if ($readFailure -eq 'unreadable') {", "    if ($false) {",
        "windows-preferences-unreadable-update-exit",
    ),
    "windows-preferences-ignore-rename-failure": (
        "open-preferences.ps1", "if (![ContextRaven.PreferenceFile]::MoveFileExW($temp, $preferences, 1)) { throw 'Rename failed.' }",
        "[void] [ContextRaven.PreferenceFile]::MoveFileExW($temp, $preferences, 1)",
        "windows-preferences-rename-failure",
    ),
    "windows-preferences-allow-unknown-kind": (
        "open-preferences.ps1", ' -or [Array]::IndexOf($kinds, $args[0]) -lt 0', "",
        "windows-preferences-unknown-exit",
    ),
    "windows-preferences-accept-other-version": (
        "open-preferences.ps1",
        'if ($versionField -and (($versionField.Value -isnot [int] -and $versionField.Value -isnot [long]) -or $versionField.Value -ne 1)) {',
        'if ($false) {', "windows-preferences-version",
    ),
    "windows-preferences-drop-unknown-ids": (
        "open-preferences.ps1", '$off = $saved', '$off = @()', "windows-preferences-preserve-unknown",
    ),
    "windows-preferences-write-directly": (
        "open-preferences.ps1", "if (![ContextRaven.PreferenceFile]::MoveFileExW($temp, $preferences, 1)) { throw 'Rename failed.' }",
        '[IO.File]::WriteAllText($preferences, $json)',
        "windows-preferences-atomic-old-link",
    ),
    "windows-preferences-bom": (
        "open-preferences.ps1", '$bytes = [Text.Encoding]::UTF8.GetBytes($json)',
        '$bytes = [Text.Encoding]::UTF8.GetBytes($json)\n'
        '            if ($off.Count -eq 1) { $bytes = [byte[]] (239, 187, 191) + $bytes }',
        "windows-preferences-utf8-no-bom",
    ),
    "windows-preferences-collapse-singleton": (
        "open-preferences.ps1", '$json = @{ version = 1; off = $off } | ConvertTo-Json -Compress -ErrorAction Stop',
        '$record = @{ version = 1; off = $off }\n'
        '        if ($off.Count -eq 1) { $record.off = $off[0] }\n'
        '        $json = $record | ConvertTo-Json -Compress -ErrorAction Stop',
        "windows-preferences-off-array",
    ),
    "windows-preferences-string-version": (
        "open-preferences.ps1", '$json = @{ version = 1; off = $off } | ConvertTo-Json -Compress -ErrorAction Stop',
        '$record = @{ version = 1; off = $off }\n'
        '        if ($off.Count -eq 1) { $record.version = "1" }\n'
        '        $json = $record | ConvertTo-Json -Compress -ErrorAction Stop',
        "windows-preferences-numeric-version",
    ),
    "windows-seen-skip-session-start": (
        "status.ps1", "Write-RavenSeen $PSScriptRoot *> $null\nif ($args.Count -eq 1 -and $args[0] -ceq '--session-start') { exit 0 }",
        "if ($args.Count -eq 1 -and $args[0] -ceq '--session-start') { exit 0 }\nWrite-RavenSeen $PSScriptRoot *> $null",
        "windows-seen-session-start-exists",
    ),
    "windows-seen-skip-status": (
        "status.ps1", "Write-RavenSeen $PSScriptRoot *> $null",
        "if ($args -contains '--session-start') { Write-RavenSeen $PSScriptRoot *> $null }",
        "windows-seen-codex-exists",
    ),
    "windows-seen-direct-write": (
        "status.ps1", "[IO.File]::WriteAllText($tempFile, $json)",
        "if ($Directory.EndsWith('agents') -and [IO.File]::Exists($file)) { [IO.File]::WriteAllText($file, $json); return }\n"
        "        [IO.File]::WriteAllText($tempFile, $json)",
        "windows-seen-atomic",
    ),
    "windows-seen-public-mode": (
        "status.ps1", "Set-Acl -LiteralPath $tempFile -AclObject $acl -ErrorAction Stop", "",
        "windows-seen-mode",
    ),
    "windows-seen-codex-skip-path": (
        "status.ps1", " -and (Test-RavenPluginCache $ScriptDirectory $env:CODEX_HOME '.codex')",
        '', "windows-seen-codex-repo",
    ),
    "windows-seen-no-codex-client": (
        "status.ps1", " -and (Test-RavenPluginCache $ScriptDirectory $env:CODEX_HOME '.codex')",
        ' -and $false', "windows-seen-codex-exists",
    ),
    "windows-seen-codex-skip-env": (
        "status.ps1", '$env:CODEX_THREAD_ID -and',
        '$true -and', "windows-seen-claude-other",
    ),
    "windows-seen-codex-any-host": (
        "status.ps1", " -and (Test-RavenPluginCache $ScriptDirectory $env:CODEX_HOME '.codex')",
        " -and (Test-RavenPluginCache $ScriptDirectory $env:CLAUDE_CONFIG_DIR '.claude')", "windows-seen-codex-exists",
    ),
    "windows-seen-claude-skip-path": (
        "status.ps1", " -and (Test-RavenPluginCache $ScriptDirectory $env:CLAUDE_CONFIG_DIR '.claude')",
        '', "windows-seen-claude-repo",
    ),
    "windows-seen-no-claude-client": (
        "status.ps1", " -and (Test-RavenPluginCache $ScriptDirectory $env:CLAUDE_CONFIG_DIR '.claude')",
        ' -and $false', "windows-seen-installed-claude-exists",
    ),
    "windows-seen-claude-skip-env": (
        "status.ps1", '$env:CLAUDECODE -and',
        '$true -and', "windows-seen-claude-manual",
    ),
    "windows-seen-claude-any-host": (
        "status.ps1", " -and (Test-RavenPluginCache $ScriptDirectory $env:CLAUDE_CONFIG_DIR '.claude')",
        " -and (Test-RavenPluginCache $ScriptDirectory $env:CODEX_HOME '.codex')", "windows-seen-claude-other",
    ),
    "windows-seen-cache-marketplace": (
        "status.ps1", "'plugins/cache'", "'plugins'", "windows-seen-claude-marketplace",
    ),
    "windows-seen-inherited-git-dir": (
        "status.ps1", "$start.EnvironmentVariables.Remove($name)", "$null", "windows-seen-inherited-git",
    ),
    "windows-seen-no-antigravity-client": (
        "status.ps1", "\n        return 'antigravity'", "\n        return 'unknown'", "windows-seen-antigravity-exists",
    ),
    "windows-seen-skip-hook-guard": (
        "plugins/context-raven/hooks/hooks.json", " -and !$env:PLUGIN_ROOT", "",
        "windows-seen-hook-guard-only-claude",
    ),
    "windows-seen-failure-exit": (
        "status.ps1", "    } catch { }\n    finally {\n        if ($tempFile)",
        "    } catch { exit 1 }\n    finally {\n        if ($tempFile)",
        "windows-seen-failed-rename-exit",
    ),
    "windows-seen-root-toplevel": (
        "status.ps1", "if ($gitDir -cne $commonDir) {", "if ($false) {", "windows-seen-main-worktree-root",
    ),
    "windows-seen-activity-fixed-id": (
        "status.ps1", "Write-RavenSeenFile (Join-Path $dataDirectory 'activity') $id",
        "Write-RavenSeenFile (Join-Path $dataDirectory 'activity') 'fixed'", "windows-seen-activity-two-roots",
    ),
    "windows-seen-activity-per-client": (
        "status.ps1", "Write-RavenSeenFile (Join-Path $dataDirectory 'activity') $id",
        "Write-RavenSeenFile (Join-Path $dataDirectory 'activity') \"$id-$client\"", "windows-seen-activity-same-root",
    ),
    "windows-seen-hook-git-bash": (
        "plugins/context-raven/hooks/hooks.json", "Windows_NT) powershell.exe -NoProfile -ExecutionPolicy",
        "Windows_NT) powershell.exe -ExecutionPolicy", "windows-seen-hook-git-bash",
    ),
    "windows-status-no-marker": ("status.ps1", "        Set-RavenAppMarker Write", "", "windows-status-marker-write"),
    "windows-status-ignore-inactive": (
        "status.ps1", " -and $inactive.Value) { continue }", " -and $false) { continue }", "windows-status-inactive:",
    ),
    "windows-status-ignore-marker": (
        "status.ps1", "if (!$Cached -or !(Set-RavenAppMarker Present)) {", "if ($true) {", "windows-status-uses-marker-mtime",
    ),
    "windows-status-trust-stale-marker": (
        "status.ps1", "function Get-RavenFolderStatus ([string] $Directory, [switch] $Cached) {\n    if (!(Get-RavenExecutable)) {",
        "function Get-RavenFolderStatus ([string] $Directory, [switch] $Cached) {\n"
        "    if ((!$Cached -or !(Set-RavenAppMarker Present)) -and !(Get-RavenExecutable)) {", "windows-status-stale-marker",
    ),
    "windows-status-keep-stale-marker": (
        "status.ps1", "        Set-RavenAppMarker Remove", "", "windows-status-stale-marker-removal",
    ),
    "windows-status-trust-orphaned-protocol": (
        "status.ps1", "if (!(Get-RavenExecutable)) {", "if (!(Get-RavenProtocol)) {", "windows-status-orphaned-protocol",
    ),
    "windows-open-keep-marker": ("open.ps1", "    Set-RavenAppMarker Remove", "", "windows-open-marker-remove"),
    "windows-watch-keep-marker": ("watch.ps1", "    Set-RavenAppMarker Remove", "", "windows-watch-marker-remove"),
    "windows-watch-unescaped-apostrophe": (
        "watch.ps1", "if ($character -cmatch '^[A-Za-z0-9._~-]$')",
        "if ($character -eq [char] 39 -or $character -cmatch '^[A-Za-z0-9._~-]$')", "watch-url",
    ),
    "windows-watch-request-late": (
        "watch.ps1", '            [IO.File]::Move($tempFile, $destination)',
        '            [IO.File]::Move($tempFile, "$destination.late")', "windows-watch-request-before-open",
    ),
    "windows-watch-request-wrong-path": (
        "watch.ps1", "                path = $directory", "                path = $directory + 'x'", "windows-watch-request-json",
    ),
    "windows-watch-request-no-id": (
        "watch.ps1", '            $url += "&request=$uuid"', "", "windows-watch-request-id",
    ),
    "windows-watch-request-for-watched": (
        "watch.ps1", "if ($status.Status -notin @('app-missing', 'watched', 'inside')) {",
        "if ($status.Status -notin @('app-missing', 'inside')) {", "windows-watch-reveal-watched",
    ),
    "windows-watch-request-for-inside": (
        "watch.ps1", "if ($status.Status -notin @('app-missing', 'watched', 'inside')) {",
        "if ($status.Status -notin @('app-missing', 'watched')) {", "windows-watch-reveal-inside",
    ),
    "windows-watch-request-id-on-write-failure": (
        "watch.ps1", "    } catch {\n        if ($tempFile)", '    } catch {\n        $url += "&request=missing"\n        if ($tempFile)',
        "windows-watch-write-failure",
    ),
    "windows-install-no-consent": (
        "install.ps1", "if ($args.Count -ne 1 -or $args[0] -cne '--yes') {", "if ($false) {", "windows-install-consent",
    ),
    "windows-install-no-checksum": (
        "install.ps1", 'if ((Get-FileHash -LiteralPath $installer -Algorithm SHA256 -ErrorAction Stop).Hash -ine $artifact.sha256) {',
        "if ($false) {", "windows-install-checksum",
    ),
    "windows-install-no-size": (
        "install.ps1", 'if ((Get-Item -LiteralPath $installer -ErrorAction Stop).Length -ne $artifact.size) {',
        "if ($false) {", "windows-install-size",
    ),
    "windows-install-lookalike-host": (
        "install.ps1", 'function Test-RavenDownloadUrl ([string] $Url) {',
        "function Test-RavenDownloadUrl ([string] $Url) {\n    if ($Url -clike 'https://downloads.contextraven.com.evil/*') { return $true }",
        "windows-install-lookalike",
    ),
    "windows-install-embedded-host": (
        "install.ps1", 'function Test-RavenDownloadUrl ([string] $Url) {',
        'function Test-RavenDownloadUrl ([string] $Url) {\n    if ($Url -clike "https://*$downloadRoot*") { return $true }',
        "windows-install-embedded",
    ),
    "windows-install-allow-traversal": (
        "install.ps1", """ -and "/$path/" -cnotmatch '/\\.{1,2}/'""", "", "windows-install-traversal",
    ),
    "windows-install-file-without-test": (
        "install.ps1", "$env:CONTEXT_RAVEN_TEST -ceq '1' -and ", "", "windows-install-local-manifest",
    ),
    "windows-install-file-artifact-without-test": (
        "install.ps1", "if (!(Test-RavenDownloadUrl $artifact.url)) {",
        "if (!(Test-RavenDownloadUrl $artifact.url) -and !$artifact.url.StartsWith('file:///')) {",
        "windows-install-local-artifact",
    ),
    "windows-install-reject-arm64": (
        "install.ps1", "if ($build -ge 22000) { $supportedArchitectures += 12 }", "",
        "windows-install-arm64-windows11",
    ),
    "windows-install-ignore-arm64-build": (
        "install.ps1", "$build -ge 22000", "$true", "windows-install-arm64-windows10",
    ),
    "windows-install-allow-x86": (
        "install.ps1", "$supportedArchitectures = @(9)", "$supportedArchitectures = @(9, 0)",
        "windows-install-x86",
    ),
    "windows-install-optional-version": (
        "install.ps1", """ -or
        $artifact.version -isnot [string] -or $artifact.version -cnotmatch '\\A[0-9]+\\.[0-9]+\\.[0-9]+([-+][A-Za-z0-9.+-]+)?\\z'""",
        "", "windows-install-missing",
    ),
    "windows-install-string-size": (
        "install.ps1", "($artifact.size -isnot [int] -and $artifact.size -isnot [long]) -or ",
        "", "windows-install-wrong-type",
    ),
    "windows-install-allow-invalid-signature": (
        "install.ps1", "$signatureStatus -ne 'Valid' -or ", "", "windows-install-bad-signature",
    ),
    "windows-install-allow-unsigned": (
        "install.ps1", "if ($signatureStatus -ne 'Valid' -or !(Test-RavenPublisher $authenticode.SignerCertificate))",
        "if ($signatureStatus -ne 'NotSigned' -and ($signatureStatus -ne 'Valid' -or !(Test-RavenPublisher $authenticode.SignerCertificate)))",
        "windows-install-unsigned",
    ),
    "windows-install-ignore-publisher": (
        "install.ps1", " -or !(Test-RavenPublisher $authenticode.SignerCertificate)", "", "windows-install-other-publisher",
    ),
    "windows-install-substring-publisher": (
        "install.ps1", "!(Test-RavenPublisher $authenticode.SignerCertificate)",
        "!([string] $authenticode.SignerCertificate.Subject).Contains('Netmark s. r. o.')", "windows-install-lookalike-publisher",
    ),
    "windows-install-require-exact-subject": (
        "install.ps1", "!(Test-RavenPublisher $authenticode.SignerCertificate)",
        "$authenticode.SignerCertificate.Subject -cne 'Netmark s. r. o.'", "windows-install-netmark",
    ),
    "windows-install-ignore-country": (
        "install.ps1", """($countries.Count -eq 0 -or ($countries.Count -eq 1 -and $countries[0] -cin @('C=SK', 'C="SK"')))""",
        "$true", "windows-install-wrong-country",
    ),
    "windows-install-require-country": (
        "install.ps1", "$countries.Count -eq 0 -or ", "", "windows-install-optional-country",
    ),
    "windows-install-ignore-organization": (
        "install.ps1", '$organizations.Count -eq 1 -and $organizations[0] -cin @("O=$publisher", "O=`"$publisher`"") -and',
        "", "windows-install-wrong-organization",
    ),
    "windows-install-split-quoted-subject": (
        "install.ps1", r'(?=(?:[^"]*"[^"]*")*[^"]*\z)', "", "windows-install-quoted-organization",
    ),
    "windows-install-ignore-cn": (
        "install.ps1", '$commonNames.Count -eq 1 -and $commonNames[0] -cin @("CN=$publisher", "CN=`"$publisher`"") -and',
        "$true -and", "windows-install-missing-cn",
    ),
    "windows-install-ignore-simple-name": (
        "install.ps1", " -or $Certificate.GetNameInfo('SimpleName', $false) -cne $publisher",
        "", "windows-install-wrong-simple-name",
    ),
    "windows-install-ignore-process-exit": (
        "install.ps1", "if ($null -eq $process.ExitCode -or $process.ExitCode -ne 0) {", "if ($false) {", "windows-install-process-exit",
    ),
    "windows-install-no-process-handle": ("install.ps1", "    $null = $process.Handle", "", "windows-install-process-handle"),
    "windows-install-no-wait": ("install.ps1", "    $process.WaitForExit()", "", "windows-install-waits"),
    "windows-install-wait-for-tree": (
        "install.ps1", "Start-Process -FilePath $installer -PassThru",
        "Start-Process -FilePath $installer -PassThru -Wait", "windows-install-no-tree-wait",
    ),
    "windows-install-no-marker": ("install.ps1", "    Set-RavenAppMarker Write", "", "windows-install-marker-write"),
    "windows-install-no-manifest-cap": (
        "install.ps1", "Save-RavenDownload $manifestUrl $manifestPath 65536",
        "Save-RavenDownload $manifestUrl $manifestPath 131072", "windows-install-manifest-limit",
    ),
    "windows-install-no-artifact-cap": (
        "install.ps1", "Save-RavenDownload $artifact.url $installer $artifact.size",
        "Save-RavenDownload $artifact.url $installer ($artifact.size + 1)", "windows-install-oversized",
    ),
    "windows-install-no-connect-timeout": ("install.ps1", "--connect-timeout 10 ", "", "windows-install-download-options"),
    "windows-install-no-transfer-timeout": ("install.ps1", "--max-time 120 ", "", "windows-install-download-options"),
    "windows-install-use-curl-config": ("install.ps1", "curl.exe -q ", "curl.exe ", "windows-install-download-options"),
    "windows-install-allow-http": ("install.ps1", "$protocol = '=https'", "$protocol = '=http,https'", "windows-install-download-options"),
    "windows-install-follow-redirects": ("install.ps1", "curl.exe -q ", "curl.exe -q --location ", "windows-install-download-options"),
    "windows-install-accept-redirect": ("install.ps1", " -or $status -cne $expectedStatus", "", "windows-install-download-redirect"),
    "windows-install-ignore-curl-exit": ("install.ps1", "$LASTEXITCODE -ne 0 -or ", "", "windows-install-manifest-limit"),
    "windows-skill-skip-decline-marker": (
        "plugins/context-raven/skills/context-raven/SKILL.md", "[IO.File]::WriteAllText($declined, '')", "$null",
        "windows-install-decline-write",
    ),
    "windows-skill-keep-decline-marker": (
        "plugins/context-raven/skills/context-raven/SKILL.md", "Remove-Item -LiteralPath $declined", "$null",
        "windows-install-decline-clear",
    ),
}


def checkout(source, target, catalog):
    for name in (".claude-plugin", "plugins", "tests"):
        shutil.copytree(source / name, target / name)
    shutil.copyfile(source / "README.md", target / "README.md")
    (target / ".agents/plugins").mkdir(parents=True)
    shutil.copyfile(catalog, target / ".agents/plugins/marketplace.json")


def run(tree, windows_exe, *, mod=False):
    env = os.environ.copy()
    if windows_exe:
        command = [windows_exe, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "tests/windows.ps1"]
    elif mod:
        command = ["claude", "plugin", "test", "plugins/context-raven"]
        env["CLAUDE_CONFIG_DIR"] = str(tree / ".claude-check")
    else:
        command = ["sh", "tests/run.sh"]
    return subprocess.run(
        command, cwd=tree, env=env, text=True, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, timeout=180, check=False,
    )


def copy_for_restore(source, target):
    if os.name == "nt":
        shutil.copy2(source, target)
    else:
        subprocess.run(["cp", "-p", str(source), str(target)], check=True)


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("cases", nargs="*", default=["all"])
parser.add_argument("--catalog", type=Path, help="override the source marketplace for a copied tree")
parser.add_argument("--windows-exe", help="run Windows mutations with this PowerShell executable on Windows")
args = parser.parse_args()
source = Path(__file__).resolve().parents[1]
catalog = (args.catalog or source / ".agents/plugins/marketplace.json").resolve(strict=True)
mutations = WINDOWS_MUTATIONS if args.windows_exe else {**MUTATIONS, **MOD_MUTATIONS}
cases = mutations if args.cases == ["all"] else args.cases
with tempfile.TemporaryDirectory(prefix="context-raven-mutations-") as directory:
    parent = Path(directory)
    pristine = parent / "control"
    checkout(source, pristine, catalog)
    result = run(pristine, args.windows_exe)
    print(result.stdout, end="", flush=True)
    if result.returncode:
        raise SystemExit("FAIL mutation control did not pass")

    for name in cases:
        file, old, new, assertion = mutations[name]
        tree = parent / name
        shutil.copytree(pristine, tree)
        path = tree / (file if "/" in file else f"{SCRIPT_DIR}/{file}")
        original = path.read_text(encoding="utf-8")
        # SessionStart and later events share command fragments. Keep older mutations
        # scoped to the original event, still requiring a unique anchor within it.
        region = original
        if name.startswith("windows-policy-"):
            before, separator, after = original.partition('"UserPromptSubmit"')
            if not separator:
                raise SystemExit(f"FAIL {name}: event anchor missing")
            if name.endswith("-prompt"):
                region = after
                original = before + separator + after
                offset = len(before + separator)
            else:
                region = before
                offset = 0
        elif file.endswith(("hooks.json", "plugin.json")) and not name.startswith(("prompt-", "windows-prompt-")):
            event = "PreInvocation" if file == "plugins/context-raven/hooks.json" else "UserPromptSubmit"
            region = original.partition(f'"{event}"')[0]
        if region.count(old) != 1:
            raise SystemExit(f"FAIL {name}: mutation anchor must occur once")
        if not name.startswith("windows-policy-"):
            offset = 0
        mutated = original[:offset] + region.replace(old, new) + original[offset + len(region):]
        if name == "status-logical-path":
            mutated = mutated.replace("pwd -P &&", "pwd -L &&")
        backup = parent / (name + ".backup")
        copy_for_restore(path, backup)
        mod = name in MOD_MUTATIONS
        prefix = r"\(fail\) [^\r\n]*" if mod else "FAIL "
        try:
            path.write_text(mutated, encoding="utf-8")
            result = run(tree, args.windows_exe, mod=mod)
        finally:
            copy_for_restore(backup, path)
            if path.read_bytes() != backup.read_bytes():
                raise SystemExit(f"FAIL {name}: restored bytes do not match backup")
        match = re.search(fr"{prefix}{re.escape(assertion)}[^\r\n]*", result.stdout)
        if result.returncode != 1 or not match:
            print(result.stdout, end="", flush=True)
            raise SystemExit(f"FAIL {name}: expected failing assertion {assertion!r}")
        line = result.stdout.count("\n", 0, match.start()) + 1
        print(f"{name} -> exit {result.returncode}, output line {line}: {match.group()} [restored]", flush=True)
