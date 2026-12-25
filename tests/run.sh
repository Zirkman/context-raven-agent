#!/bin/sh
set -eu

repo=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
scripts="$repo/plugins/context-raven/skills/context-raven/scripts"
fixtures="$repo/tests/fixtures"
work=$(mktemp -d "${TMPDIR:-/tmp}/context-raven-test.XXXXXXXX")
work=$(CDPATH='' cd -- "$work" && pwd -P)
server_url=
server_pid=
worktrees=
cleanup() {
    if [ -n "$server_url" ]; then
        curl -q --silent --noproxy '*' --max-time 2 "$server_url/stop" >/dev/null || :
    fi
    if [ -n "$server_pid" ]; then wait "$server_pid" || :; fi
    if [ -n "$worktrees" ]; then rm -rf -- "$worktrees"; fi
    python3 -c 'from pathlib import Path; import shutil,sys; p=Path(sys.argv[1]); assert p.name.startswith("context-raven-test."); shutil.rmtree(p)' "$work"
}
trap cleanup 0
trap 'exit 1' 1 2 15

fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
equal() { [ "$2" = "$3" ] || fail "$1 expected <$2>, got <$3>"; }
contains() { case "$3" in *"$2"*) ;; *) fail "$1 expected <$2> in <$3>" ;; esac; }
first() { sed -n '1p'; }

export HOME="$work/home"
export XDG_CONFIG_HOME="$work/config"
export CONTEXT_RAVEN_MIRROR="$work/mirror.json"
export CONTEXT_RAVEN_INSTALL_DIR="$work/system-applications"
export OPENER_LOG="$work/opener"
export WATCH_OPEN_LOG="$work/watch-opener.jsonl"
export WATCH_RENAME_LOG="$work/watch-rename"
export WATCH_FIXTURE="$fixtures/check_watch_request.py"
export RAVEN_TEST_KERNEL=Darwin
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
unset CODEX_HOME CLAUDE_CONFIG_DIR CLAUDE_PLUGIN_ROOT CLAUDECODE PLUGIN_ROOT CODEX_THREAD_ID CONTEXT_RAVEN_AUTO_WATCH_HOOK CONTEXT_RAVEN_SEEN_CLIENT
mkdir -p "$HOME/Applications/Context Raven.app" "$work/bin"
for command in open xdg-open; do
    cat > "$work/bin/$command" <<'STUB'
#!/bin/sh
case "${1-}" in
    -Ra) exit 0 ;;
    -g) python3 "$WATCH_FIXTURE" capture "$2" || exit 1 ;;
    contextraven://watch\?*) python3 "$WATCH_FIXTURE" capture "$1" || exit 1 ;;
esac
printf '%s\n' "${0##*/}" "$@" >> "$OPENER_LOG"
if [ "${RAVEN_TEST_HANDOFF_READ_STDIN:-}" = 1 ]; then
    IFS= read -r line || :
fi
if [ -n "${RAVEN_TEST_HANDOFF_SLEEP:-}" ]; then
    sleep "$RAVEN_TEST_HANDOFF_SLEEP"
fi
if [ -n "${RAVEN_TEST_HANDOFF_RELEASE:-}" ]; then
    for _ in 1 2 3 4 5; do
        [ -e "$RAVEN_TEST_HANDOFF_RELEASE" ] && break
        sleep 1
    done
fi
if [ -n "${RAVEN_TEST_HANDOFF_LOG:-}" ]; then
    printf '%s\n' "${CONTEXT_RAVEN_SEEN_CLIENT:-}" "$(pwd -P)" "$(cat "$3")" >> "$RAVEN_TEST_HANDOFF_LOG"
fi
[ "${RAVEN_TEST_HANDOFF_NOISE:-}" != 1 ] || printf '%s\n' 'opener output on stdout'
[ "${RAVEN_TEST_HANDOFF_FAIL:-}" != 1 ]
STUB
done
cat > "$work/bin/mv" <<'STUB'
#!/bin/sh
case "${4-}" in
    */agents/*.json|*/activity/*.json)
        if [ -n "${RAVEN_TEST_SEEN_MOVE_LOG:-}" ]; then
            case "$3" in *.json) exit 1 ;; esac
            [ "${3%/*}" = "${4%/*}" ] || exit 1
            printf '%s\n' "$4" >> "$RAVEN_TEST_SEEN_MOVE_LOG"
        fi
        if [ "${RAVEN_TEST_SEEN_MOVE_FAIL:-}" = 1 ]; then
            printf '%s\n' 'Fixture stamp rename failed.' >&2
            exit 1
        fi
        ;;
    */watch-requests/*.json)
        if [ -f "$3" ] && [ ! -e "$4" ] && [ "${3%/*}" = "${4%/*}" ]; then
            printf '%s\n' staged >> "$WATCH_RENAME_LOG"
        fi
        [ "${RAVEN_TEST_REQUEST_MOVE_FAIL:-}" != 1 ] || exit 1
        ;;
    */open-preferences.json)
        if [ -f "$3" ] && [ "${3%/*}" = "${4%/*}" ] && [ "$3" != "$4" ]; then
            printf '%s\n' staged >> "$PREFERENCES_RENAME_LOG"
        fi
        [ "${RAVEN_TEST_PREFS_MOVE_FAIL:-}" != 1 ] || exit 1
        ;;
esac
exec /bin/mv "$@"
STUB
cat > "$work/bin/uname" <<'STUB'
#!/bin/sh
case "$1" in
    -s) printf '%s\n' "$RAVEN_TEST_KERNEL" ;;
    -sr) printf '%s\n' "$RAVEN_TEST_KERNEL 2834-fixture" ;;
esac
STUB
cat > "$work/bin/defaults" <<'STUB'
#!/bin/sh
[ "$1" = read ] && [ "$3" = CFBundleShortVersionString ] && printf '%s\n' "${RAVEN_TEST_APP_VERSION-12.34.56}"
STUB
cat > "$work/bin/xdg-mime" <<'STUB'
#!/bin/sh
case "$2 $3" in
    'default x-scheme-handler/contextraven') printf '%s' "${RAVEN_TEST_HANDLER:-}" ;;
    'filetype '*) printf '%s\n' text/markdown ;;
    'default text/markdown') printf '%s' "${RAVEN_TEST_FILE_HANDLER:-}" ;;
esac
STUB
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH"

(
    config="$work/preferences config"
    mkdir "$config"
    export CONTEXT_RAVEN_MIRROR="$config/app-mirror.json"
    export PREFERENCES_RENAME_LOG="$work/preferences-renames"
    preferences="$config/open-preferences.json"
    command="$scripts/open-preferences.sh"
    all_on=$(printf '%s\n' 'html on' 'images on' 'video-audio on' 'yaml-json on')
    images_off=$(printf '%s\n' 'html on' 'images off' 'video-audio on' 'yaml-json on')

    before=$(ls -a "$config")
    code=0
    result=$("$command" images off 2>&1) || code=$?
    equal preferences-no-mirror-exit 1 "$code"
    contains preferences-no-mirror-message 'Start Context Raven' "$result"
    equal preferences-no-mirror-no-write "$before" "$(ls -a "$config")"
    printf '%s\n' '{"version":1,"folders":[],"opens":["png"]}' > "$CONTEXT_RAVEN_MIRROR"
    before=$(ls -a "$config")
    code=0
    result=$("$command" images off 2>&1) || code=$?
    equal preferences-legacy-exit 1 "$code"
    contains preferences-legacy-message 'Update or start Context Raven' "$result"
    equal preferences-legacy-no-write "$before" "$(ls -a "$config")"
    printf '%s\n' '{"version":1,"opens":["md"],"kinds":{}}' > "$CONTEXT_RAVEN_MIRROR"
    code=0
    result=$("$command" html off 2>&1) || code=$?
    equal preferences-empty-kinds-exit 1 "$code"
    equal preferences-empty-kinds-message 'Update or start Context Raven to make the file-opening settings available.' "$result"
    equal preferences-empty-kinds-no-write "$before" "$(ls -a "$config")"
    sed -n '2,$p' "$repo/plugins/context-raven/tests/open-mirror.ts" |
        sed '1s/^[^`]*`//; $s/`$//' > "$CONTEXT_RAVEN_MIRROR"
    equal preferences-missing "$all_on" "$("$command")"
    [ ! -e "$preferences" ] || fail preferences-list-no-write
    printf '%s\n' '{"version":1,"off":["images"],}' > "$preferences"
    equal preferences-malformed "$all_on" "$("$command")"
    printf '%s\n' '{"version":2,"off":["images"]}' > "$preferences"
    equal preferences-version "$all_on" "$("$command")"
    printf '%s\n' '{"version":1,"off":["images",42]}' > "$preferences"
    equal preferences-malformed-off "$all_on" "$("$command")"

    check_refused_update() {
        cp "$preferences" "$work/preferences-refused"
        before=$(ls -a "$config")
        code=0
        result=$("$command" html off 2>&1) || code=$?
        equal "preferences-$1-update-exit" 1 "$code"
        equal "preferences-$1-update-message" "$2" "$result"
        cmp -s "$work/preferences-refused" "$preferences" || fail "preferences-$1-update-keeps-bytes"
        equal "preferences-$1-update-no-stage" "$before" "$(ls -a "$config")"
    }

    printf '%s\n' '{"version":2,"off":["images","future"],"extra":1}' > "$preferences"
    check_refused_update version 'Update the Context Raven plugin to change file-opening settings.'
    python3 -c 'import json; d=0
for _ in range(40): d=[d]
print(json.dumps({"version":1,"off":["images","future"],"extra":d}))' > "$preferences"
    check_refused_update unreadable "Could not read file-opening settings. Remove $preferences to reset them."

    check_duplicate_preferences() {
        printf '%s\n' "$2" > "$preferences"
        check_refused_update "$1" "Could not read file-opening settings. Remove $preferences to reset them."
        equal "preferences-$1-list" "$all_on" "$("$command")"
    }

    check_duplicate_preferences duplicate-off '{"version":1,"off":["future"],"off":["images"]}'
    check_duplicate_preferences duplicate-off-null '{"version":1,"off":["images","future"],"off":null}'
    check_duplicate_preferences duplicate-version '{"version":2,"version":1,"off":["images"]}'
    check_duplicate_preferences duplicate-escaped-off '{"version":1,"off":["images"],"o\u0066f":[]}'
    check_duplicate_preferences duplicate-escaped-version '{"version":1,"versi\u006fn":2,"off":["images"]}'
    printf '%s\n' '{"version":1,"off":["images"],"extra":[{"off":null,"version":2},"off"],"note":"version"}' > "$preferences"
    equal preferences-ignore-nested-keys "$images_off" "$("$command")"

    printf '%s\n' '{"version":1,"off":["future\u0020kind\n\"\\","images\u0000"]}' > "$preferences"
    cp "$preferences" "$work/preferences-before"
    for kind in fonts "../images" "images
fonts"; do
        code=0
        result=$("$command" "$kind" off 2>&1) || code=$?
        equal preferences-unknown-exit 2 "$code"
        contains preferences-valid-kinds 'Valid kinds:' "$result"
        contains preferences-valid-kinds yaml-json "$result"
    done
    code=0
    result=$("$command" images maybe 2>&1) || code=$?
    equal preferences-invalid-state 2 "$code"
    code=0
    result=$("$command" images 2>&1) || code=$?
    equal preferences-arity 2 "$code"
    code=0
    result=$("$command" images off extra 2>&1) || code=$?
    equal preferences-arity 2 "$code"
    cmp -s "$work/preferences-before" "$preferences" || fail preferences-invalid-no-write
    equal preferences-off-result "$images_off" "$("$command" images off)"
    equal preferences-off-persisted "$images_off" "$("$command")"
    python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); assert p == {"version":1,"off":["future kind\n\"\\","images\0","images"]}, "FAIL preferences-preserve-unknown"' "$preferences"
    equal preferences-staged staged "$(cat "$PREFERENCES_RENAME_LOG")"
    equal preferences-off-idempotent "$images_off" "$("$command" images off)"
    python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["off"].count("images") == 1, "FAIL preferences-no-duplicate"' "$preferences"
    cp "$preferences" "$work/preferences-before-failure"
    before=$(ls -a "$config")
    code=0
    result=$(RAVEN_TEST_PREFS_MOVE_FAIL=1 "$command" images on 2>&1) || code=$?
    equal preferences-rename-failure 1 "$code"
    contains preferences-rename-message 'Could not save' "$result"
    cmp -s "$work/preferences-before-failure" "$preferences" || fail preferences-failed-write-keeps-prior
    equal preferences-failed-write-cleans-stage "$before" "$(ls -a "$config")"
    equal preferences-on-result "$all_on" "$("$command" images on)"
    equal preferences-on-persisted "$all_on" "$("$command")"
    python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["off"] == ["future kind\n\"\\","images\0"], "FAIL preferences-on-preserves-unknown"' "$preferences"
    python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["kinds"]["future kind"]=["ext"]; json.dump(d,open(p,"w"))' "$CONTEXT_RAVEN_MIRROR"
    equal preferences-mirror-defined-kind "$(printf '%s\n' "$all_on" 'future kind off')" "$("$command" 'future kind' off)"
    equal preferences-only-config-files "$(printf '%s\n' . .. app-mirror.json open-preferences.json)" "$(ls -a "$config")"

    if [ "$(id -u)" -ne 0 ]; then (
        cp "$preferences" "$work/preferences-before-readonly"
        before=$(ls -a "$config")
        trap 'chmod u+w "$config"' 0
        chmod a-w "$config"
        code=0
        result=$("$command" images off 2>&1) || code=$?
        equal preferences-readonly-exit 1 "$code"
        equal preferences-readonly-message 'Could not save file-opening settings.' "$result"
        cmp -s "$work/preferences-before-readonly" "$preferences" || fail preferences-readonly-keeps-bytes
        equal preferences-readonly-no-stage "$before" "$(ls -a "$config")"
    ); else
        printf '%s\n' 'SKIP read-only preferences directory (root can write)'
    fi

    mv "$preferences" "$work/preferences-before-directory"
    # Create a real directory at the destination after the staged file has been created.
    # An unguarded mv would put the staged file inside it and report success.
    cat > "$work/bin/mktemp" <<'STUB'
#!/bin/sh
staged=$(command -p mktemp "$@") || exit 1
if [ -n "${RAVEN_TEST_PREFS_DIRECTORY:-}" ]; then
    mkdir "$RAVEN_TEST_PREFS_DIRECTORY" || exit 1
fi
printf '%s\n' "$staged"
STUB
    chmod +x "$work/bin/mktemp"
    code=0
    result=$(RAVEN_TEST_PREFS_DIRECTORY="$preferences" "$command" images off 2>&1) || code=$?
    equal preferences-directory-exit 1 "$code"
    equal preferences-directory-message 'Could not save file-opening settings.' "$result"
    equal preferences-directory-empty "$(printf '%s\n' . ..)" "$(ls -a "$preferences")"
    equal preferences-directory-no-stage "$(printf '%s\n' . .. app-mirror.json open-preferences.json)" "$(ls -a "$config")"
    code=0
    result=$("$command" images off 2>&1) || code=$?
    equal preferences-existing-directory-exit 1 "$code"
    equal preferences-existing-directory-message "Could not read file-opening settings. Remove $preferences to reset them." "$result"
    rmdir "$preferences"
    equal preferences-first-update "$(printf '%s\n' "$images_off" 'future kind on')" "$("$command" images off)"
    equal preferences-first-persisted "$(printf '%s\n' "$images_off" 'future kind on')" "$("$command")"
    printf '%s\n' 'PASS file-opening preferences on disk'
)

hook_command=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hooks"]["SessionStart"][0]["hooks"][0]["command"])' \
    "$repo/plugins/context-raven/hooks/hooks.json")
seen_hook_command=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hooks"]["SessionStart"][1]["hooks"][0]["command"])' \
    "$repo/plugins/context-raven/hooks/hooks.json")

milliseconds() { python3 -c 'import time; print(time.time_ns() // 1_000_000)'; }
check_seen() {
    python3 - "$1" "$2" "$3" "$4" "$5" "$6" <<'PY'
import json
from pathlib import Path
import stat
import sys
import time

label, target, client, manifest, root, start = sys.argv[1:]
path = Path(target)
assert path.is_file(), f"FAIL {label}: {path.name} missing"
seen = json.loads(path.read_text(encoding="utf-8"))
version = json.loads(Path(manifest).read_text(encoding="utf-8"))["version"]
assert seen == dict(client=client, pluginVersion=version, lastSeen=seen.get("lastSeen"),
                projectRoot=root or None), f"FAIL {label}: fields or values differ: {seen!r}"
timestamp = seen["lastSeen"]
assert type(timestamp) is int and int(start) // 1000 * 1000 <= timestamp <= time.time_ns() // 1_000_000, "FAIL seen-timestamp"
assert stat.S_IMODE(path.stat().st_mode) == 0o600, "FAIL seen-mode"
PY
}

check_activity() {
    python3 - "$1" "$2" "$3" <<'PY'
import json
from pathlib import Path
import stat
import sys

label, target, agent = sys.argv[1:]
path = Path(target)
assert path.is_file(), f"FAIL {label}: {path.name} missing"
record = json.loads(path.read_text(encoding="utf-8"))
stamp = json.loads(Path(agent).read_text(encoding="utf-8"))
assert record == {key: stamp[key] for key in ("projectRoot", "lastSeen", "client")}, f"FAIL {label}: {record!r}"
assert stat.S_IMODE(path.stat().st_mode) == 0o600, "FAIL seen-activity-mode"
PY
}

for host in claude codex; do
    cache="$HOME/.$host/plugins/cache"
    mkdir -p "$cache"
    cp -R "$repo/plugins/context-raven" "$cache/"
done
codex_scripts="$HOME/.codex/plugins/cache/context-raven/skills/context-raven/scripts"
claude_scripts="$HOME/.claude/plugins/cache/context-raven/skills/context-raven/scripts"

(
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
    plugin="$repo/plugins/context-raven"
    export CONTEXT_RAVEN_MIRROR="$work/seen/mirror.json"
    export XDG_CONFIG_HOME="$work/seen-config"
    agents="$work/seen/agents"
    activity="$work/seen/activity"
    project="$work/Účty \"local\" $(printf 'folder\\\tline')"
    git init -q "$project"
    git -C "$project" -c user.name='Test Fixture' -c user.email='test@example.invalid' \
        -c core.hooksPath=/dev/null commit -q --allow-empty -m 'Activity fixture'
    git -C "$project" worktree add -q --detach "$work/seen-linked"
    git clone -q --bare "$project" "$work/seen-bare.git"
    git -C "$work/seen-bare.git" worktree add -q --detach "$work/seen-bare-linked"
    mkdir "$project/child" "$work/no-git"
    ln -s "$project" "$work/seen-link"
    mkdir -p "$XDG_CONFIG_HOME/context-raven-agent"
    touch "$XDG_CONFIG_HOME/context-raven-agent/no-auto-watch"
    cd "$project/child"

    equal seen-auto-watch-silent '' "$(CLAUDE_PLUGIN_ROOT="$plugin" sh -c "$hook_command" 2>&1)"
    [ ! -e "$agents" ] || fail 'seen-auto-watch-blocking'
    before=$(milliseconds)
    equal seen-hook-silent '' "$(CLAUDE_PLUGIN_ROOT="$plugin" sh -c "$seen_hook_command" 2>&1)"
    claude_stamp="$agents/claude-code.json"
    check_seen seen-session-start "$claude_stamp" claude-code "$plugin/.claude-plugin/plugin.json" "$project" "$before"
    set -- "$activity/"*.json
    equal seen-activity-first-file 1 "$#"
    project_activity=$1
    check_activity seen-activity-claude "$project_activity" "$claude_stamp"
    [ ! -e "$OPENER_LOG" ] || fail 'seen-opt-out opened a link'
    # A guarded non-Claude hook must leave even an existing Claude stamp alone.
    cp "$claude_stamp" "$work/seen-original"
    PLUGIN_ROOT="$plugin" CLAUDE_PLUGIN_ROOT="$plugin" sh -c "$seen_hook_command"
    cmp -s "$work/seen-original" "$claude_stamp" || fail 'seen-guard'
    equal seen-guard-only-claude claude-code.json "$(ls -A "$agents")"

    cat > "$work/bin/powershell.exe" <<'STUB'
#!/bin/sh
printf '%s\n' "$@" | paste -sd '|' - > "$RAVEN_TEST_POWERSHELL_ARGS"
STUB
    chmod +x "$work/bin/powershell.exe"
    bash_plugin="$work/Git Bash plugin"
    ln -s "$plugin" "$bash_plugin"
    OS=Windows_NT CLAUDE_PLUGIN_ROOT="$bash_plugin" RAVEN_TEST_POWERSHELL_ARGS="$work/seen-powershell-args" \
        sh -c "$seen_hook_command"
    equal seen-hook-git-bash "-NoProfile|-ExecutionPolicy|Bypass|-File|$bash_plugin/skills/context-raven/scripts/status.ps1|--session-start" \
        "$(cat "$work/seen-powershell-args")"
    prompt_hook_command=$(python3 -c 'import json,sys; hook = json.load(open(sys.argv[1]))["hooks"].get("UserPromptSubmit"); assert hook, "FAIL prompt-claude-hook"; print(hook[0]["hooks"][0]["command"])' "$plugin/hooks/hooks.json")
    OS=Windows_NT CLAUDE_PLUGIN_ROOT="$bash_plugin" RAVEN_TEST_POWERSHELL_ARGS="$work/prompt-powershell-args" \
        sh -c "$prompt_hook_command"
    equal prompt-hook-git-bash "-NoProfile|-ExecutionPolicy|Bypass|-File|$bash_plugin/skills/context-raven/scripts/status.ps1|--prompt" \
        "$(cat "$work/prompt-powershell-args")"

    before=$(milliseconds)
    cp "$project_activity" "$work/seen-activity-original"
    (
        CODEX_THREAD_ID=test CLAUDECODE=1 PLUGIN_ROOT="$plugin" "$codex_scripts/status.sh" --help >/dev/null
        cmp -s "$work/seen-activity-original" - <&3 || fail 'seen-activity-atomic'
    ) 3< "$project_activity"
    codex_stamp="$agents/codex.json"
    check_seen seen-codex "$codex_stamp" codex "$plugin/.codex-plugin/plugin.json" "$project" "$before"
    equal seen-activity-same-root "${project_activity##*/}" "$(ls -A "$activity" | paste -sd ',' -)"
    check_activity seen-activity-last-writer "$project_activity" "$codex_stamp"

    for location in "$project" "$work/seen-link" "$work/seen-linked"; do
        (
            cd "$location"
            rm "$codex_stamp"
            CODEX_THREAD_ID=fixture "$codex_scripts/status.sh" --help >/dev/null
        )
        check_seen seen-main-worktree "$codex_stamp" codex "$plugin/.codex-plugin/plugin.json" "$project" "$before"
        check_activity seen-activity-main-worktree "$project_activity" "$codex_stamp"
    done
    second="$work/second-project"
    git init -q "$second"
    cp "$project_activity" "$work/seen-activity-original"
    (cd "$second" && CODEX_THREAD_ID=fixture "$codex_scripts/status.sh" --help >/dev/null)
    set -- "$activity/"*.json
    equal seen-activity-two-roots 2 "$#"
    cmp -s "$work/seen-activity-original" "$project_activity" || fail 'seen-activity-first-root-overwritten'
    for other do
        [ "$other" = "$project_activity" ] || check_activity seen-activity-second-root "$other" "$codex_stamp"
    done
    expected_activity_names=$(ls -A "$activity" | paste -sd ',' -)

    # Keep an open handle to the old stamp while the script publishes the new one.
    python3 - "$codex_stamp" "$codex_scripts/status.sh" "$work/no-git" <<'PY'
from pathlib import Path
import os
import subprocess
import sys

target, command, cwd = sys.argv[1:]
path = Path(target)
with path.open("rb") as old:
    previous = old.read()
    subprocess.run([command, "--help"], cwd=cwd, env=dict(os.environ, CODEX_THREAD_ID="test"),
                   stdout=subprocess.DEVNULL, check=True)
    old.seek(0)
    assert old.read() == previous and os.fstat(old.fileno()).st_ino != path.stat().st_ino, "FAIL seen-atomic"
assert sorted(p.name for p in path.parent.iterdir()) == ["claude-code.json", "codex.json"], "FAIL seen-cleanup"
PY
    check_seen seen-codex-outside-git "$codex_stamp" codex "$plugin/.codex-plugin/plugin.json" '' "$before"
    equal seen-activity-outside-git "$expected_activity_names" "$(ls -A "$activity" | paste -sd ',' -)"
    (cd "$work/seen-bare-linked" && CODEX_THREAD_ID=fixture "$codex_scripts/status.sh" --help >/dev/null)
    check_seen seen-bare-linked "$codex_stamp" codex "$plugin/.codex-plugin/plugin.json" '' "$before"
    cp "$codex_stamp" "$work/seen-codex-original"
    code=0
    output=$(RAVEN_TEST_SEEN_MOVE_FAIL=1 CODEX_THREAD_ID=test "$codex_scripts/status.sh" a b 2>&1) || code=$?
    equal seen-failed-rename-exit 2 "$code"
    equal seen-failed-rename-output 'status=unknown root=
Use an existing directory with a single-line path.' "$output"
    cmp -s "$work/seen-codex-original" "$codex_stamp" || fail 'seen-failed-rename altered the previous stamp'
    equal seen-failed-rename-cleanup 2 "$(find "$agents" -type f | wc -l | tr -d ' ')"

    # Each run gets empty data so a prior stamp cannot satisfy the assertion.
    for host in claude codex; do
        if [ "$host" = claude ]; then
            marker=CLAUDECODE=1
            installed=$claude_scripts
            other=$codex_scripts
        else
            marker=CODEX_THREAD_ID=fixture
            installed=$codex_scripts
            other=$claude_scripts
        fi
        for location in repo other manual; do
            data="$work/seen-$host-$location"
            label="seen-$host-$location"
            case "$location" in
                repo) env "$marker" CONTEXT_RAVEN_MIRROR="$data/mirror.json" "$scripts/status.sh" --help >/dev/null ;;
                other) env "$marker" CONTEXT_RAVEN_MIRROR="$data/mirror.json" "$other/status.sh" --help >/dev/null ;;
                manual) CONTEXT_RAVEN_MIRROR="$data/mirror.json" "$installed/status.sh" --help >/dev/null ;;
            esac
            equal "$label" unknown.json "$(ls -A "$data/agents")"
            check_seen "$label" "$data/agents/unknown.json" unknown "$plugin/.claude-plugin/plugin.json" "$project" "$before"
            check_activity "$label-activity" "$data/activity/"*.json "$data/agents/unknown.json"
        done
    done
    data="$work/seen-installed-claude"
    CLAUDECODE=1 CONTEXT_RAVEN_MIRROR="$data/mirror.json" "$claude_scripts/status.sh" --help >/dev/null
    check_seen seen-installed-claude "$data/agents/claude-code.json" claude-code "$plugin/.claude-plugin/plugin.json" "$project" "$before"

    # The host's folder may be a link or lie elsewhere. A marketplace clone beside the cache is not installed.
    linked="$work/linked host home"
    mkdir -p "$linked" "$work/dotfiles"
    for host in codex claude; do
        if [ "$host" = claude ]; then marker=CLAUDECODE=1; home=CLAUDE_CONFIG_DIR; client=claude-code; else
            marker=CODEX_THREAD_ID=fixture; home=CODEX_HOME; client=codex; fi
        moved="$work/dotfiles/$host"
        mkdir -p "$moved/plugins/cache" "$moved/plugins/marketplaces"
        cp -R "$plugin" "$moved/plugins/cache/"
        cp -R "$plugin" "$moved/plugins/marketplaces/"
        ln -s "$moved" "$linked/.$host"
        data="$work/seen-$host-linked-home"
        env "$marker" HOME="$linked" CONTEXT_RAVEN_MIRROR="$data/mirror.json" \
            "$linked/.$host/plugins/cache/context-raven/skills/context-raven/scripts/status.sh" --help >/dev/null
        equal "seen-$host-linked-home" "$client.json" "$(ls -A "$data/agents")"
        data="$work/seen-$host-custom-home"
        env "$marker" "$home=$moved" CONTEXT_RAVEN_MIRROR="$data/mirror.json" \
            "$moved/plugins/cache/context-raven/skills/context-raven/scripts/status.sh" --help >/dev/null
        equal "seen-$host-custom-home" "$client.json" "$(ls -A "$data/agents")"
        data="$work/seen-$host-marketplace"
        env "$marker" "$home=$moved" CONTEXT_RAVEN_MIRROR="$data/mirror.json" \
            "$moved/plugins/marketplaces/context-raven/skills/context-raven/scripts/status.sh" --help >/dev/null
        equal "seen-$host-marketplace" unknown.json "$(ls -A "$data/agents")"
    done
    # A Git variable that the session inherited must not name another project.
    data="$work/seen-inherited-git"
    GIT_DIR="$second/.git" CONTEXT_RAVEN_MIRROR="$data/mirror.json" "$scripts/status.sh" --help >/dev/null
    check_seen seen-inherited-git "$data/agents/unknown.json" unknown "$plugin/.claude-plugin/plugin.json" "$project" "$before"

    # Antigravity's converted package has its own manifest alongside the skill.
    agy="$work/.gemini/config/plugins/context-raven"
    mkdir -p "$agy/skills/context-raven"
    cp -R "$scripts" "$agy/skills/context-raven/"
    printf '%s\n' '{"name":"context-raven","version":"18.29.37"}' > "$agy/plugin.json"
    "$agy/skills/context-raven/scripts/status.sh" --help >/dev/null
    check_seen seen-antigravity "$agents/antigravity.json" antigravity "$agy/plugin.json" "$project" "$before"
    # A native install has a manifest of its own. It wins over a converted root plugin.json and over the Claude one.
    agy_native="$work/.gemini/antigravity-ide/plugins/context-raven"
    mkdir -p "$agy_native/skills/context-raven" "$agy_native/.antigravity-plugin" "$agy_native/.claude-plugin"
    cp -R "$scripts" "$agy_native/skills/context-raven/"
    printf '%s\n' '{"name":"context-raven","version":"18.29.38"}' > "$agy_native/.antigravity-plugin/plugin.json"
    printf '%s\n' '{"name":"context-raven","version":"1.2.3"}' > "$agy_native/.claude-plugin/plugin.json"
    printf '%s\n' '{"name":"context-raven","version":"4.5.6"}' > "$agy_native/plugin.json"
    "$agy_native/skills/context-raven/scripts/status.sh" --help >/dev/null
    check_seen seen-antigravity-native-manifest "$agents/antigravity.json" antigravity "$agy_native/.antigravity-plugin/plugin.json" "$project" "$before"

    for script in "$scripts"/*.sh; do
        # Preferences have their own check that the config contains only the mirror and preference file.
        [ "${script##*/}" != open-preferences.sh ] || continue
        rm -f "$agents/unknown.json"
        before=$(milliseconds)
        code=0
        output=$("$script" --help 2>&1) || code=$?
        check_seen "seen-entry-${script##*/}" "$agents/unknown.json" unknown "$plugin/.claude-plugin/plugin.json" "$project" "$before"
        mkdir -p "$work/seen-blocked"
        printf 'file\n' > "$work/seen-blocked/agents"
        blocked_code=0
        blocked_output=$(CONTEXT_RAVEN_MIRROR="$work/seen-blocked/mirror.json" "$script" --help 2>&1) || blocked_code=$?
        equal "seen-failure-exit-${script##*/}" "$code" "$blocked_code"
        equal "seen-failure-output-${script##*/}" "$output" "$blocked_output"
    done
    code=0
    output=$(CONTEXT_RAVEN_MIRROR="$work/seen-blocked/mirror.json" CLAUDE_PLUGIN_ROOT="$plugin" sh -c "$seen_hook_command" 2>&1) || code=$?
    equal seen-hook-failure-exit 0 "$code"
    equal seen-hook-failure-output '' "$output"

    before=$(milliseconds)
    CONTEXT_RAVEN_MIRROR='' "$scripts/status.sh" --help >/dev/null
    check_seen seen-default-mirror "$HOME/Library/Application Support/com.contextraven.desktop/agents/unknown.json" \
        unknown "$plugin/.claude-plugin/plugin.json" "$project" "$before"
    printf '%s\n' 'PASS seen stamps through the Claude hook, activity-writing scripts and the main Git worktree'

    python3 - "$plugin" "$work" "$project" "${project_activity##*/}" <<'PY'
import json, os, shutil, subprocess, sys, time
from pathlib import Path

plugin, work, project, name = map(Path, sys.argv[1:])
data = work / "prompt-data"
activity = data / "activity"
record = activity / name
expected = work / "prompt-expected.json"
claude = json.loads((plugin / "hooks/hooks.json").read_text())["hooks"]
codex = json.loads((plugin / ".codex-plugin/plugin.json").read_text()).get("hooks", {}).get("hooks")
assert codex, "FAIL codex-manifest-hooks"
agy = json.loads((plugin / "hooks.json").read_text()).get("context-raven")
assert agy, "FAIL antigravity-hooks-layout"
assert claude.get("UserPromptSubmit"), "FAIL prompt-claude-hook"
commands = {client: config["UserPromptSubmit"][0]["hooks"][0]["command"]
            for client, config in (("claude-code", claude), ("codex", codex))}
assert agy.get("PreInvocation"), "FAIL prompt-antigravity-hook"
commands["antigravity"] = agy["PreInvocation"][0]["command"]

def run(client, cwd=work / "seen-linked", payload=None, guard=False, plugin=plugin):
    env = dict(os.environ, CONTEXT_RAVEN_MIRROR=str(data / "mirror.json"),
               CLAUDE_PLUGIN_ROOT=str(plugin), PLUGIN_ROOT=str(plugin) if guard or client != "claude-code" else "",
               CONTEXT_RAVEN_SEEN_CLIENT="", CODEX_THREAD_ID="")
    if payload is None and client == "antigravity":
        payload = json.dumps(dict(cwd=str(cwd), lastUserInput="hello", hookEventName="PreInvocation",
                                  invocationNum=1, initialNumSteps=2))
    if payload is None:
        payload = json.dumps(dict(cwd=str(cwd), prompt="hello", hook_event_name="UserPromptSubmit"))
    if client == "antigravity":
        cwd = plugin
        env["GIT_DIR"] = str(plugin / "missing")
    result = subprocess.run(["sh", "-c", commands[client]], cwd=cwd, env=env, input=payload.encode(),
                            capture_output=True, timeout=2)
    assert result.returncode == 0, f"FAIL prompt-{client}-exit"
    assert result.stdout == (b"{}\n" if client == "antigravity" else b"") and not result.stderr, f"FAIL prompt-{client}-output"

def snapshot(path=record):
    return path.read_bytes(), path.stat().st_mtime_ns, path.stat().st_ino

for client in commands:
    run(client)
    assert not data.exists(), "FAIL prompt-missing-data"
data.mkdir()
run("claude-code", guard=True)
for invalid in ("{", "{}", '{"cwd":"."}', '{"cwd":"/missing","cwd":"/"}'):
    run("antigravity", payload=invalid)
assert not list(data.iterdir()), "FAIL prompt-invalid-project"
run("codex", work / "no-git")
assert (data / "agents").is_dir(), "FAIL prompt-agent-outside-git"
assert [json.loads(p.read_bytes())["projectRoot"] for p in (data / "agents").iterdir()] == [None], "FAIL prompt-agent-outside-git"
run("codex")
assert record.is_file(), "FAIL prompt-first-write"
# zsh parses the whole polyglot before running it, including the PowerShell branch.
for shell in ("bash", "zsh"):
    if shutil.which(shell):
        stale = json.loads(record.read_bytes())
        stale["lastSeen"] = int(time.time() * 1000) - 3700000
        record.write_text(json.dumps(stale))
        start = int(time.time()) * 1000
        env = dict(os.environ, PLUGIN_ROOT=str(plugin), CONTEXT_RAVEN_MIRROR=str(data / "mirror.json"))
        result = subprocess.run([shell, "-c", commands["codex"]], cwd=work / "seen-linked",
                                env=env, capture_output=True, timeout=2)
        assert result.returncode == 0 and not result.stdout and not result.stderr, f"FAIL prompt-codex-{shell}"
        assert start <= json.loads(record.read_bytes())["lastSeen"] <= time.time() * 1000, f"FAIL prompt-codex-{shell}-refresh"

for client in commands:
    stale = json.loads(record.read_bytes())
    stale["lastSeen"] = int(time.time() * 1000) - 3590000
    record.write_text(json.dumps(stale))
    before = snapshot()
    run(client)
    assert snapshot() == before, "FAIL prompt-hour"
    if client == "antigravity":
        second = work / "second-project"
        run("codex", second)
        other, = set(activity.iterdir()) - {record}
        for path in (record, other):
            old = json.loads(path.read_bytes())
            old["lastSeen"] = int(time.time() * 1000) - 3700000
            path.write_text(json.dumps(old))
        untouched = snapshot(other)
        start = int(time.time()) * 1000
        run(client, payload=json.dumps(dict(hookEventName="PreInvocation", cwd=str(work / "seen-linked"),
                                            workspacePaths=[str(second)], lastUserInput="test")))
        current = json.loads(record.read_bytes())
        assert start <= current["lastSeen"] <= time.time() * 1000, "FAIL prompt-antigravity-cwd"
        assert current == dict(projectRoot=str(project), lastSeen=current["lastSeen"], client=client), "FAIL prompt-antigravity-project"
        assert snapshot(other) == untouched, "FAIL prompt-antigravity-workspace"
        other.unlink()
    stale["lastSeen"] = int(time.time() * 1000) + 3600000
    record.write_text(json.dumps(stale))
    start = int(time.time()) * 1000
    run(client)
    assert start <= json.loads(record.read_bytes())["lastSeen"] <= time.time() * 1000, "FAIL prompt-future"
    stale["lastSeen"] = int(time.time() * 1000) - 3700000
    record.write_text(json.dumps(stale))
    start = int(time.time()) * 1000
    payload = json.dumps(dict(hookEventName="PreInvocation", workspacePaths=[str(work / "seen-linked")],
                              lastUserInput="test")) if client == "antigravity" else None
    run(client, payload=payload)
    assert record.is_file(), f"FAIL prompt-{client}-missing"
    value = json.loads(record.read_bytes())
    assert start <= value["lastSeen"] <= time.time() * 1000, f"FAIL prompt-{client}-refresh"
    assert value == dict(projectRoot=str(project), lastSeen=value["lastSeen"], client=client), f"FAIL prompt-{client}-record"
    assert sorted(data.iterdir()) == [activity, data / "agents"] and list(activity.iterdir()) == [record], "FAIL prompt-extra-files"
    # Backdate only mtime. A recent lastSeen must still prevent a replacement.
    os.utime(record, (1, 1))
    before = snapshot()
    run(client)
    assert snapshot() == before, "FAIL prompt-throttle"
expected.write_text(json.dumps(dict(projectRoot=str(project), lastSeen=value["lastSeen"], client="antigravity")))

# The agent record: a prompt repairs or raises it and never lowers its version.
version = json.loads((plugin / ".codex-plugin/plugin.json").read_text())["version"]
newer = work / "plugin-0.10.0"
shutil.copytree(plugin, newer)
for manifest in newer.glob(".*-plugin/plugin.json"):
    manifest.write_text(manifest.read_text().replace(f'"version": "{version}"', '"version": "0.10.0"'))

def put(path, owner, recorded, age=0, **other):
    value = dict(client=owner, pluginVersion=recorded, lastSeen=int(time.time() * 1000) - age, projectRoot=None)
    value.update(other)
    path.write_text(json.dumps(value))

def written(path, client, label, recorded=version, root=str(project), **options):
    start = int(time.time()) * 1000
    run(client, **options)
    assert path.is_file(), f"FAIL {label}"
    try:
        value = json.loads(path.read_bytes())
    except ValueError:
        value = {}
    assert value == dict(client=client, pluginVersion=recorded, lastSeen=value.get("lastSeen"),
                         projectRoot=root) and start <= value["lastSeen"] <= time.time() * 1000, f"FAIL {label}"

def kept(path, client, label, **options):
    before = snapshot(path)
    run(client, **options)
    assert snapshot(path) == before, f"FAIL {label}"

main_data = data
for client in commands:
    data = work / f"agent-data-{client}"
    data.mkdir()
    path = data / "agents" / f"{client}.json"
    written(path, client, "prompt-agent-missing")
    other, = (data / "activity").iterdir()
    # A current activity record does not stop the version write.
    put(path, client, "0.0.1")
    before = snapshot(other)
    written(path, client, "prompt-agent-independent")
    assert snapshot(other) == before, "FAIL prompt-agent-activity-throttle"
    put(path, client, "0.9.0")
    written(path, client, "prompt-agent-numeric", recorded="0.10.0", plugin=newer)
    for age in (0, 3700000):
        put(path, client, "99.0.0", age)
        kept(path, client, "prompt-agent-higher")
        put(path, client, "0.0.1-beta", age)
        kept(path, client, "prompt-agent-unfamiliar")
    put(path, client, version, 3590000)
    kept(path, client, "prompt-agent-fresh")
    for age in (3700000, -3600000):
        put(path, client, version, age)
        written(path, client, "prompt-agent-hour")
    put(path, client, "   ")
    written(path, client, "prompt-agent-blank")
    # Valid and higher, but over 16 KiB: the app refuses it, so a prompt replaces it.
    put(path, client, "99.0.0", projectRoot="x" * 20000)
    written(path, client, "prompt-agent-oversized")
    other.write_text(json.dumps(dict(projectRoot="x" * 20000, lastSeen=int(time.time() * 1000), client=client)))
    run(client)
    assert other.stat().st_size <= 16384, "FAIL prompt-activity-oversized"
    put(path, client, "99.0.0", client="other")
    written(path, client, "prompt-agent-invalid")
    for broken in ("{", "{}", json.dumps(dict(client=client, pluginVersion="99.0.0", lastSeen="1", projectRoot=None)),
                   json.dumps(dict(client=client, pluginVersion="99.0.0", lastSeen=1, projectRoot=1))):
        path.write_text(broken)
        written(path, client, "prompt-agent-broken")
    put(path, client, "0.0.1")
    written(path, client, "prompt-agent-outside-git", root=None, cwd=work / "no-git")
    # A session start always writes, also after a downgrade.
    put(path, client, "99.0.0")
    env = dict(os.environ, CONTEXT_RAVEN_MIRROR=str(data / "mirror.json"), CONTEXT_RAVEN_SEEN_CLIENT=client,
               CLAUDE_PLUGIN_ROOT=str(plugin), PLUGIN_ROOT="" if client == "claude-code" else str(plugin))
    subprocess.run(["sh", plugin / "skills/context-raven/scripts/status.sh", "--session-start"],
                   cwd=work / "seen-linked", env=env, check=True, timeout=2)
    assert json.loads(path.read_bytes())["pluginVersion"] == version, "FAIL prompt-agent-session-start"
    # An agents folder that refuses writes must not break the prompt.
    put(path, client, "0.0.1")
    path.parent.chmod(0o500)
    if os.access(path.parent, os.W_OK):
        os.environ["RAVEN_TEST_SEEN_MOVE_FAIL"] = "1"
    try:
        kept(path, client, "prompt-agent-read-only")
    finally:
        path.parent.chmod(0o700)
        os.environ.pop("RAVEN_TEST_SEEN_MOVE_FAIL", None)
data = main_data
activity.chmod(0o500)
# A privileged runner can bypass mode bits. Force the same failure at rename there.
if os.access(activity, os.W_OK):
    os.environ["RAVEN_TEST_SEEN_MOVE_FAIL"] = "1"
try:
    for client in commands:
        run(client, work / "second-project")
    assert list(activity.iterdir()) == [record], "FAIL prompt-read-only"
    # The outer polyglot also masks failures. Check the script's own exit independently.
    result = subprocess.run(["sh", plugin / "skills/context-raven/scripts/status.sh", "--prompt"],
                            cwd=work / "second-project", env=dict(os.environ, CONTEXT_RAVEN_MIRROR=str(data / "mirror.json")),
                            capture_output=True, timeout=2)
    assert result.returncode == 0 and not result.stdout and not result.stderr, "FAIL prompt-write-error"
finally:
    activity.chmod(0o700)
PY
    check_activity prompt-activity "$work/prompt-data/activity/${project_activity##*/}" "$work/prompt-expected.json"
    echo 'PASS prompt hooks refresh activity and agent records, never lower a version, stay silent'
)

for script in "$scripts"/*.sh; do
    sh -n "$script"
    contains "help-${script##*/}" 'Usage:' "$("$script" --help)"
done
python3 - "$fixtures/mirror.json" "$CONTEXT_RAVEN_MIRROR" "$work" <<'PY'
import json
from pathlib import Path
import sys

template, destination = map(Path, sys.argv[1:3])
safe_base = json.dumps(sys.argv[3], ensure_ascii=False)[1:-1]
destination.write_text(template.read_text(encoding="utf-8").replace("__BASE__", safe_base), encoding="utf-8")
PY
mkdir -p "$work/a/b/child" "$work/a/bc" "$work/unwatched" "$work/back\slash" \
    "$work/double\"quote" "$work/café 🐦" "$work/escaped-slash" "$work/Účty"
ln -s "$work/a/b" "$work/link"
newline_dir=$(printf 'line\nbreak')
mkdir "$work/$newline_dir"
status() { "$scripts/status.sh" "$1" | first; }

equal status-watched "status=watched root=$work/a/b" "$(status "$work/a/b")"
equal status-inside "status=inside root=$work/a/b" "$(status "$work/a/b/child")"
equal status-not-watched 'status=not-watched root=' "$(status "$work/unwatched")"
equal status-sibling 'status=not-watched root=' "$(status "$work/a/bc")"
equal status-canonical "status=watched root=$work/a/b" "$(status "$work/link")"
equal status-escaped-quote "status=watched root=$work/double\"quote" "$(status "$work/double\"quote")"
equal status-escaped-backslash "status=watched root=$work/back\slash" "$(status "$work/back\slash")"
equal status-escaped-unicode "status=watched root=$work/café 🐦" "$(status "$work/café 🐦")"
equal status-escaped-slash "status=watched root=$work/escaped-slash" "$(status "$work/escaped-slash")"
equal status-literal-unicode "status=watched root=$work/Účty" "$(status "$work/Účty")"
control_dir=$(printf '\b\f\r\t')
mkdir "$work/$control_dir"
printf '{"version":1,"folders":[{"path":"%s/\\b\\f\\r\\t"}]}\n' "$work" > "$work/controls.json"
equal status-escaped-controls "status=watched root=$work/$control_dir" \
    "$(CONTEXT_RAVEN_MIRROR="$work/controls.json" status "$work/$control_dir")"
equal status-unknown 'status=unknown root=' "$(CONTEXT_RAVEN_MIRROR="$work/absent" status "$work/a/b")"
printf '{"version":1,"folders":[{"path":"%s/a/b"}] broken}' "$work" > "$work/broken.json"
equal status-invalid-json 'status=unknown root=' "$(CONTEXT_RAVEN_MIRROR="$work/broken.json" status "$work/a/b")"
missing=$(RAVEN_TEST_KERNEL=Linux "$scripts/status.sh" "$work/a/b")
equal status-app-missing 'status=app-missing root=' "$(printf '%s\n' "$missing" | first)"
contains status-download 'https://www.contextraven.com/download' "$missing"
app_default_mirror="$HOME/Library/Application Support/com.contextraven.desktop/watched-folders.json"
mkdir -p "$(dirname "$app_default_mirror")"
cp "$CONTEXT_RAVEN_MIRROR" "$app_default_mirror"
equal status-default-mirror "status=watched root=$work/a/b" \
    "$(CONTEXT_RAVEN_MIRROR='' status "$work/a/b")"
equal status-default-directory "status=watched root=$work/a/b" \
    "$(cd "$work/a/b" && "$scripts/status.sh" | first)"
printf '%s\n' 'PASS status, canonical paths and JSON escapes'
# The View: row (hooks/register.tsx) reads the mirror itself and spells its location a third time.
for file in "$scripts/status.sh" "$scripts/status.ps1" "$repo/plugins/context-raven/hooks/register.tsx"; do
    for name in com.contextraven.desktop watched-folders.json; do
        contains "mirror-location ${file##*/}" "$name" "$(cat "$file")"
    done
done
printf '%s\n' 'PASS mirror location in every reader'

special="$work/Účty 2026 #&%+ '\"\\"
mkdir "$special"
expected_prefix=$(python3 -c 'from urllib.parse import quote; import sys; print(quote(sys.argv[1], safe=""))' "$work")
expected_url="contextraven://watch?path=${expected_prefix}%2F%C3%9A%C4%8Dty%202026%20%23%26%25%2B%20%27%22%5C"
equal watch-url "$expected_url" "$("$scripts/watch.sh" --print-url "$special")"
equal watch-suppressed 'This folder is watched.' "$("$scripts/watch.sh" --print-url "$work/a/b")"
equal watch-suppressed-inside "This folder is inside the watched folder $work/a/b." \
    "$("$scripts/watch.sh" --print-url "$work/a/b/child")"
equal watch-reveal "contextraven://watch?path=${expected_prefix}%2Fa%2Fb&reveal=1" \
    "$("$scripts/watch.sh" --print-url --reveal "$work/a/b")"
[ ! -e "$OPENER_LOG" ] || fail 'watch-print opened a link'
requests="$work/watch-requests"
default_requests="${app_default_mirror%/*}/watch-requests"
[ ! -e "$requests" ] || fail 'watch-print-request'

"$scripts/watch.sh" "$work/a/b" >/dev/null
"$scripts/watch.sh" "$work/a/b/child" >/dev/null
[ ! -e "$OPENER_LOG" ] && [ ! -e "$requests" ] || fail 'watch-covered-no-handoff'
for covered in watched inside; do
    suffix='%2Fa%2Fb'
    dir="$work/link"
    if [ "$covered" = inside ]; then suffix="$suffix%2Fchild"; dir="$dir/child"; fi
    "$scripts/watch.sh" --reveal "$dir" >/dev/null
    equal "watch-reveal-$covered" "$(printf 'open\ncontextraven://watch?path=%s%s&reveal=1' "$expected_prefix" "$suffix")" \
        "$(cat "$OPENER_LOG")"
    [ ! -e "$requests" ] && [ ! -e "$WATCH_RENAME_LOG" ] || fail "watch-reveal-$covered wrote a request"
    rm "$OPENER_LOG"
done

for path in / // "$HOME" "$work/missing" "$work/$newline_dir" "$app_default_mirror"; do
    code=0
    output=$("$scripts/watch.sh" "$path" 2>&1) || code=$?
    label=${path##*/}
    case "$label" in *break) label=newline ;; esac
    equal "watch-refuse ${label:-root}" 2 "$code"
    case "$output" in *contextraven://*) fail "watch-refuse opened or printed a URL for $label" ;; esac
done
[ ! -e "$OPENER_LOG" ] && [ ! -e "$requests" ] || fail 'watch-refused-request'
started_at=$(date +%s)
check_request() { python3 "$WATCH_FIXTURE" check "$1" "$2" "$started_at"; }
equal watch-handoff 'Sent the folder to Context Raven.' "$("$scripts/watch.sh" "$special")"
equal watch-silent-argv "$(printf 'open\n-g\n%s' "$(sed -n '3p' "$OPENER_LOG")")" "$(cat "$OPENER_LOG")"
case "$(sed -n '3p' "$OPENER_LOG")" in "$expected_url"'&request='* ) ;; *) fail watch-silent-url ;; esac
case "$(sed -n '3p' "$OPENER_LOG")" in *'&reveal='*) fail watch-silent-reveal ;; esac
check_request watch-request "$special"
equal watch-request-atomic staged "$(cat "$WATCH_RENAME_LOG" 2>/dev/null || :)"
rm "$requests/"*.json "$OPENER_LOG"
started_at=$(date +%s)
"$scripts/watch.sh" --reveal "$special" >/dev/null
reveal_url=$(sed -n '2p' "$OPENER_LOG")
equal watch-new-reveal-argv "$(printf 'open\n%s' "$reveal_url")" "$(cat "$OPENER_LOG")"
case "$reveal_url" in "$expected_url"'&request='*'&reveal=1') ;; *) fail watch-new-reveal-url ;; esac
python3 "$WATCH_FIXTURE" check watch-new-reveal-request "$special" "$started_at" reveal
rm "$requests/"*.json "$OPENER_LOG"

inactive_data="$work/inactive-status"
mkdir "$inactive_data" "$work/later-inactive"
check_inactive_status_and_watch() {
    cat > "$CONTEXT_RAVEN_MIRROR" <<EOF
{"version":1,"inactive":true,"folders":[
  {"inactive": true,"path":"$work/a/b"},
  {"path":"$work/a/bc","inactive":false},
  {"path":"$work/unwatched","metadata":{"inactive":true}},
  {"path":"$work/escaped-slash","inactive":"true"},
  {"path":"$work/later-inactive","inactive":true}
]}
EOF
    equal status-inactive 'status=not-watched root=' "$(status "$work/a/b")"
    equal status-inactive-path-first 'status=not-watched root=' "$(status "$work/later-inactive")"
    equal status-inside-inactive 'status=not-watched root=' "$(status "$work/a/b/child")"
    for folder in a/bc unwatched escaped-slash; do
        equal "status-active $folder" "status=watched root=$work/$folder" "$(status "$work/$folder")"
        equal "watch-active $folder" 'This folder is watched.' "$("$scripts/watch.sh" "$work/$folder")"
    done
    [ ! -e "$OPENER_LOG" ] && [ ! -e "$inactive_data/watch-requests" ] || fail 'watch-active opened a link or wrote a request'
    started_at=$(date +%s)
    equal watch-inactive-handoff 'Sent the folder to Context Raven.' "$("$scripts/watch.sh" "$work/a/b")"
    equal watch-inactive-opener open "$(first < "$OPENER_LOG")"
    equal watch-inactive-link-count 1 "$(grep -c '^contextraven://' "$OPENER_LOG")"
    check_request watch-inactive-request "$work/a/b"
}
(
    CONTEXT_RAVEN_MIRROR="$inactive_data/mirror.json" OPENER_LOG="$inactive_data/opener" \
        WATCH_OPEN_LOG="$inactive_data/watch.jsonl" WATCH_RENAME_LOG="$inactive_data/rename" check_inactive_status_and_watch
)
printf '%s\n' 'PASS inactive status and explicit watch handoff'

CONTEXT_RAVEN_MIRROR='' "$scripts/watch.sh" "$special" >/dev/null
check_request watch-default-request "$special"
rm "$default_requests/"*.json "$OPENER_LOG"

RAVEN_TEST_KERNEL=Linux RAVEN_TEST_HANDLER=raven.desktop "$scripts/watch.sh" "$special" >/dev/null
equal watch-xdg-open xdg-open "$(first < "$OPENER_LOG")"
check_request watch-linux-request "$special"
rm "$requests/"*.json "$OPENER_LOG"

RAVEN_TEST_REQUEST_MOVE_FAIL=1 "$scripts/watch.sh" "$special" >/dev/null
# No request written: the app will ask, so the link comes forward (no -g) for its dialog.
equal watch-write-failure "$(printf 'open\n%s' "$expected_url")" "$(cat "$OPENER_LOG")"
[ -z "$(ls -A "$requests")" ] || fail 'watch-write-failure-leftover'
rm "$OPENER_LOG"
RAVEN_TEST_KERNEL=Linux RAVEN_TEST_HANDLER=raven.desktop CONTEXT_RAVEN_MIRROR='' "$scripts/watch.sh" "$special" >/dev/null
equal watch-linux-no-mirror "$(printf 'xdg-open\n%s' "$expected_url")" "$(cat "$OPENER_LOG")"
[ -z "$(ls -A "$default_requests")" ] || fail 'watch-linux-no-mirror-request'
rm "$OPENER_LOG"
rmdir "$requests"
missing_data="$work/missing-app"
git init -q "$work/missing-project"
(cd "$work/missing-project" && RAVEN_TEST_KERNEL=Linux CONTEXT_RAVEN_MIRROR="$missing_data/mirror.json" \
    "$scripts/watch.sh" "$special" >/dev/null)
equal watch-app-missing-opener xdg-open "$(first < "$OPENER_LOG")"
equal watch-app-missing "$expected_url" "$(sed -n '2p' "$OPENER_LOG")"
equal seen-app-missing-config 'activity,agents' "$(ls -A "$missing_data" | paste -sd ',' -)"
[ -d "$missing_data/agents" ] && [ -d "$missing_data/activity" ] || fail 'seen-app-missing-directories'
rm "$OPENER_LOG"
note="$work/-test file.md"
: > "$note"
"$scripts/open.sh" "$note"
equal open-command open "$(first < "$OPENER_LOG")"
equal open-file-args "-a|Context Raven|$note" "$(sed -n '2,4p' "$OPENER_LOG" | paste -sd '|' -)"
rm "$OPENER_LOG"
code=0
"$scripts/open.sh" "$work/missing" >/dev/null 2>&1 || code=$?
equal open-missing 2 "$code"
RAVEN_TEST_KERNEL=Linux RAVEN_TEST_HANDLER=raven.desktop RAVEN_TEST_FILE_HANDLER=raven.desktop "$scripts/open.sh" "$note"
equal open-linux-association "$(printf 'xdg-open\n%s' "$note")" "$(cat "$OPENER_LOG")"
rm "$OPENER_LOG"
code=0
RAVEN_TEST_KERNEL=Linux RAVEN_TEST_HANDLER=raven.desktop RAVEN_TEST_FILE_HANDLER=other.desktop \
    "$scripts/open.sh" "$note" >/dev/null 2>&1 || code=$?
equal open-linux-other-app 1 "$code"
[ ! -e "$OPENER_LOG" ] || fail 'open dispatched a refused path'
printf '%s\n' 'PASS watch URL, refusals, reveal and file handoff'

marker="$XDG_CONFIG_HOME/context-raven-agent/app-installed"
status "$work" >/dev/null
[ -f "$marker" ] || fail status-marker-write
touch -t 200001010000 "$marker"
marker_time=$(LC_ALL=C ls -l "$marker")
equal status-uses-marker 'status=not-watched root=' \
    "$("$scripts/status.sh" --cached "$work" | first)"
equal status-uses-marker-mtime "$marker_time" "$(LC_ALL=C ls -l "$marker")"
rmdir "$HOME/Applications/Context Raven.app"
equal status-stale-marker 'status=app-missing root=' \
    "$("$scripts/status.sh" --cached "$work" | first)"
[ ! -e "$marker" ] || fail status-stale-marker-removal
# The uncached control finds the app through the slow lookup even without a bundle in either path.
equal status-uncached-lookup 'status=not-watched root=' "$(status "$work")"
[ -f "$marker" ] || fail 'watch-custom-location installed marker missing'
"$scripts/watch.sh" "$special" >/dev/null
check_request watch-custom-location "$special"
rm "$requests/"*.json "$OPENER_LOG"
mkdir "$HOME/Applications/Context Raven.app"
code=0
RAVEN_TEST_HANDOFF_FAIL=1 "$scripts/open.sh" "$note" >/dev/null 2>&1 || code=$?
equal open-failed-handoff 1 "$code"
[ ! -e "$marker" ] || fail open-marker-remove
equal status-after-failed-handoff 'status=app-missing root=' \
    "$(RAVEN_TEST_KERNEL=Linux "$scripts/status.sh" --cached "$work" | first)"
status "$work" >/dev/null
code=0
RAVEN_TEST_HANDOFF_FAIL=1 "$scripts/watch.sh" "$special" >/dev/null 2>&1 || code=$?
equal watch-failed-handoff 1 "$code"
[ ! -e "$marker" ] || fail watch-marker-remove
[ -d "$requests" ] && [ -z "$(ls -A "$requests")" ] || fail 'watch-failed-handoff-request'
rmdir "$requests"
rm "$OPENER_LOG"
printf '%s\n' 'PASS installed marker write, reuse and invalidation'

grep -Fqx '# The cached lookup would wrongly report the app missing outside the standard folders and skip the request.' \
    "$scripts/watch.sh" || fail 'watch-cached-lookup-comment'
open_help=$(sed -n '/^## Open a file$/,/^## Send feedback$/p' "$scripts/../SKILL.md")
contains skill-open-command 'The open commands hand the file directly to Context Raven.' "$open_help"
case "$open_help" in *'The View row'*) fail 'skill-open-command describes the View row' ;; esac

sh "$repo/tests/install.sh" "$scripts" "$work" || exit "$?"

git init -q "$work/project"
git init -q "$work/a/b"
mkdir "$work/project/child"
export XDG_CONFIG_HOME="$work/hook-config"
config="$XDG_CONFIG_HOME/context-raven-agent"
# The test tree itself lives in a temp folder; name a root nothing is under, except in auto-temp.
export CONTEXT_RAVEN_TEMP_ROOTS=/nonexistent-temp-root
run_hook() { (cd "$1" && "$scripts/auto-watch.sh"); }
mkdir -p "$config"
touch "$config/no-auto-watch"
equal auto-opt-out '' "$(run_hook "$work/project")"
[ ! -e "$OPENER_LOG" ] && [ ! -e "$requests" ] && [ ! -e "$config/asked" ] || fail 'auto-opt-out left a request'
rm "$config/no-auto-watch"
git init -q "$HOME"
equal auto-home '' "$(run_hook "$HOME")"
equal auto-subdir '' "$(run_hook "$work/project/child")"
equal auto-not-git '' "$(run_hook "$work/unwatched")"
equal auto-watched '' "$(run_hook "$work/a/b")"
equal auto-inside '' "$(git init -q "$work/a/b/child" && run_hook "$work/a/b/child")"
equal auto-unknown '' "$(CONTEXT_RAVEN_MIRROR="$work/absent" run_hook "$work/project")"
equal auto-app-missing '' "$(RAVEN_TEST_KERNEL=Linux run_hook "$work/project")"
equal auto-temp '' "$(CONTEXT_RAVEN_TEMP_ROOTS="/nonexistent-temp-root $work" run_hook "$work/project")"
[ ! -e "$OPENER_LOG" ] && [ ! -e "$requests" ] && [ ! -e "$config/asked" ] || fail 'auto-ineligible left a request'
no_auto_handoff() {
    [ ! -e "$OPENER_LOG" ] && [ ! -e "$requests" ] || fail "$1 opened a link or wrote a request"
}
auto_mirror_dir="$work/auto-inactive-mirror"
mkdir "$auto_mirror_dir"
cp "$inactive_data/mirror.json" "$auto_mirror_dir/mirror.json"
equal auto-inactive-mirror '' "$(CONTEXT_RAVEN_MIRROR="$auto_mirror_dir/mirror.json" run_hook "$work/a/b")"
no_auto_handoff auto-inactive-mirror
[ ! -e "$auto_mirror_dir/watch-requests" ] && [ ! -e "$config/asked" ] || fail 'auto-inactive-mirror wrote a request or ledger'
worktrees=$(mktemp -d "$repo/.context-raven-worktree.XXXXXXXX")
git -C "$work/project" -c user.name='Test Fixture' -c user.email='test@example.invalid' \
    -c core.hooksPath=/dev/null commit -q --allow-empty -m 'Worktree fixture'
git -C "$work/project" worktree add -q --detach "$worktrees/linked"
equal auto-linked-worktree '' "$(CONTEXT_RAVEN_TEMP_ROOTS="$work" run_hook "$worktrees/linked")"
no_auto_handoff auto-linked-worktree
for version in 0.1.14 0.1.15-beta.1; do
    equal auto-old-version '' "$(RAVEN_TEST_APP_VERSION="$version" run_hook "$work/project")"
    no_auto_handoff auto-old-version
done
equal auto-unknown-version '' "$(RAVEN_TEST_APP_VERSION='' run_hook "$work/project")"
no_auto_handoff auto-unknown-version
[ ! -e "$config/asked" ] || fail 'auto-version-skip wrote a ledger'

export XDG_CONFIG_HOME="$work/legacy-off-config"
config="$XDG_CONFIG_HOME/context-raven-agent"
mkdir -p "$config"
printf '%s\n' "$work/a/b" > "$config/asked"
equal auto-linked-legacy '' "$(CONTEXT_RAVEN_TEMP_ROOTS="$work" run_hook "$worktrees/linked")"
no_auto_handoff auto-linked-legacy
[ ! -e "$config/no-auto-watch" ] || fail 'auto-linked-legacy ran the migration'
mkdir "$config/asked.lock"
equal auto-legacy-lock '' "$(run_hook "$work/project")"
no_auto_handoff auto-legacy-lock
[ ! -e "$config/no-auto-watch" ] || fail 'auto-legacy-lock ran the migration'
rmdir "$config/asked.lock"
equal auto-legacy-off '' "$(run_hook "$work/project")"
no_auto_handoff auto-legacy-off
[ -f "$config/no-auto-watch" ] || fail 'auto-legacy-off marker missing'
equal auto-legacy-off-ledger "$work/a/b" "$(cat "$config/asked")"
touch -t 200001010000 "$config/no-auto-watch"
marker_time=$(LC_ALL=C ls -l "$config/no-auto-watch")
equal auto-legacy-off-repeat '' "$(run_hook "$work/project")"
no_auto_handoff auto-legacy-off-repeat
equal auto-legacy-off-mtime "$marker_time" "$(LC_ALL=C ls -l "$config/no-auto-watch")"
rm "$config/no-auto-watch"
equal auto-legacy-reenabled 'Sent the project folder to Context Raven.' "$(run_hook "$work/project")"
check_request auto-reenabled-request "$work/project"
rm "$requests/"*.json "$OPENER_LOG"
rmdir "$requests"

export XDG_CONFIG_HOME="$work/legacy-on-config"
config="$XDG_CONFIG_HOME/context-raven-agent"
mkdir -p "$config"
printf '%s\n' "$work/a/b" > "$config/asked"
touch "$config/auto-watch"
equal auto-legacy-on 'Sent the project folder to Context Raven.' "$(run_hook "$work/project")"
check_request auto-legacy-on-request "$work/project"
[ ! -e "$config/no-auto-watch" ] || fail 'auto-legacy-on was opted out'
rm "$requests/"*.json "$OPENER_LOG"
rmdir "$requests"

export XDG_CONFIG_HOME="$work/legacy-enable-config"
config="$XDG_CONFIG_HOME/context-raven-agent"
mkdir -p "$config"
printf '%s\n' "$work/a/b" > "$config/asked"
enable_auto_watch=$(sed -n 's/ *# Enable auto-watch$//p' "$scripts/../SKILL.md")
[ -n "$enable_auto_watch" ] || fail 'auto-enable-command missing'
config="$config" sh -c "$enable_auto_watch"
equal auto-enable-before-migration 'Sent the project folder to Context Raven.' "$(run_hook "$work/project")"
check_request auto-enable-before-migration-request "$work/project"
rm "$requests/"*.json "$OPENER_LOG"
rmdir "$requests"

equal auto-codex-guard '' "$(cd "$work/project" &&
    PLUGIN_ROOT="$repo/plugins/context-raven" CLAUDE_PLUGIN_ROOT="$repo/plugins/context-raven" sh -c "$hook_command")"
[ ! -e "$OPENER_LOG" ] || fail 'auto-codex-guard opened the link'
export XDG_CONFIG_HOME="$work/fresh-hook-config"
config="$XDG_CONFIG_HOME/context-raven-agent"
equal auto-default 'Sent the project folder to Context Raven.' "$(cd "$work/project" &&
    GIT_COMMON_DIR=./.git RAVEN_TEST_APP_VERSION=0.1.15 \
    PLUGIN_ROOT='' CLAUDE_PLUGIN_ROOT="$repo/plugins/context-raven" sh -c "$hook_command")"
[ ! -e "$work/agents/claude-code.json" ] || fail 'seen-auto-watch-nested-blocking'
check_request auto-request "$work/project"
equal auto-asked-file "$work/project" "$(cat "$config/asked")"
[ ! -e "$config/no-auto-watch" ] || fail 'auto-fresh-repeat was opted out'
equal auto-request-count 1 "$(grep -c '^contextraven://' "$OPENER_LOG")"
rm "$requests/"*.json "$OPENER_LOG"
rmdir "$requests"

# Use the existing ledger and the request/link observed by the same opener as a fresh handoff.
inactive_list="${CONTEXT_RAVEN_MIRROR%/*}/inactive-removed.json"
ledger_copy="$work/asked-before-inactive"
list_copy="$work/inactive-before-handoff"
cp "$config/asked" "$ledger_copy"
ln -s "$work/project" "$work/inactive project alias"
write_inactive_list() {
    python3 - "$inactive_list" "$1" "${2:-0}" <<'PY'
import json, sys
from pathlib import Path

data = json.dumps({"roots": [sys.argv[2]]}).encode()
Path(sys.argv[1]).write_bytes(data.ljust(int(sys.argv[3])))
PY
}
check_inactive_blocked() {
    if output=$(run_hook "${2:-$work/project}" 2>&1); then
        equal "$1-output" '' "$output"
    else
        fail "$1 exited $? with <$output>"
    fi
    no_auto_handoff "$1"
    cmp -s "$config/asked" "$ledger_copy" || fail "$1 changed the ledger"
}

write_inactive_list "$work/project/child"
check_inactive_blocked auto-inactive-not-listed
[ ! -e "$config/no-auto-watch" ] || fail 'auto-fresh-repeat was opted out'
rm "$inactive_list"
check_inactive_blocked auto-inactive-missing
printf '{"roots":["%s"], "truncated":' "$work/project" > "$inactive_list"
check_inactive_blocked auto-inactive-malformed
printf '{"roots":["%s",]}' "$work/project" > "$inactive_list"
check_inactive_blocked auto-inactive-trailing-comma
printf '{"roots":["%s",3]}' "$work/project" > "$inactive_list"
check_inactive_blocked auto-inactive-invalid-shape
printf '{"roots":["%s"]}\000\n' "$work/project" > "$inactive_list"
check_inactive_blocked auto-inactive-invalid-nul
printf '{"ro\\u0000ots":["%s"]}' "$work/project" > "$inactive_list"
check_inactive_blocked auto-inactive-invalid-key
printf '{"roots":["%s"]}.\377' "$work/project" > "$inactive_list"
check_inactive_blocked auto-inactive-invalid-utf8
write_inactive_list "$work/project" 65537
check_inactive_blocked auto-inactive-oversized
write_inactive_list "$work/project"
chmod 000 "$inactive_list"
if [ ! -r "$inactive_list" ]; then check_inactive_blocked auto-inactive-unreadable; fi
chmod 600 "$inactive_list"
touch "$config/no-auto-watch"
check_inactive_blocked auto-inactive-opt-out
rm "$config/no-auto-watch"

# Even when the linked checkout itself is recorded, it remains ineligible.
printf '%s\n' "$worktrees/linked" >> "$config/asked"
cp "$config/asked" "$ledger_copy"
write_inactive_list "$worktrees/linked"
check_inactive_blocked auto-inactive-linked "$worktrees/linked"

write_inactive_list "$work/inactive project alias" 65536
cp "$inactive_list" "$list_copy"
output=$(run_hook "$work/project" 2>&1) || fail "auto-inactive-readd-exit: $? <$output>"
equal auto-inactive-readd 'Sent the project folder to Context Raven.' "$output"
check_request auto-inactive-readd-request "$work/project"
equal auto-inactive-readd-count 1 "$(grep -c '^contextraven://' "$OPENER_LOG")"
cmp -s "$config/asked" "$ledger_copy" || fail 'auto-inactive-readd changed the ledger'
cmp -s "$inactive_list" "$list_copy" || fail 'auto-inactive-readd changed the app list'
rm "$requests/"*.json "$OPENER_LOG"
rmdir "$requests"
# Emulate the app clearing the entry after accepting the request.
printf '{"roots":[]}\n' > "$inactive_list"
check_inactive_blocked auto-inactive-consumed
rm "$inactive_list"
printf '%s\n' 'PASS inactive auto-watch list, canonical matching and precedence'

# Diagnostic mode widens an enabled hook to temp folders and never enables it alone.
git init -q "$work/diag"
touch "$config/no-auto-watch" "$config/auto-watch-diagnostic"
equal auto-diagnostic-opt-out '' "$(CONTEXT_RAVEN_TEMP_ROOTS="/nonexistent-temp-root $work" run_hook "$work/diag")"
rm "$config/no-auto-watch"
equal auto-temp-diagnostic 'Sent the project folder to Context Raven.' \
    "$(CONTEXT_RAVEN_TEMP_ROOTS="/nonexistent-temp-root $work" run_hook "$work/diag")"
check_request auto-diagnostic-request "$work/diag"
rm "$config/auto-watch-diagnostic"
printf '%s\n' 'PASS auto-watch conditions, client guard and once-per-root ledger'

(
    # Codex runs plugin hooks with PLUGIN_ROOT and CLAUDE_PLUGIN_ROOT set and without
    # CODEX_THREAD_ID (measured with codex-cli 0.170.0), so the stamp command must name the client.
    # Codex adds a hook's stdout to the model's context, so both commands must print nothing.
    codex_manifest="$repo/plugins/context-raven/.codex-plugin/plugin.json"
    codex_hook() {
        python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hooks"]["hooks"]["SessionStart"][int(sys.argv[2])]["hooks"][0]["command"])' \
            "$codex_manifest" "$1"
    }
    codex_auto_command=$(codex_hook 0 2>/dev/null) || fail 'codex-manifest-hooks'
    codex_seen_command=$(codex_hook 1 2>/dev/null) || fail 'codex-manifest-hooks'
    export XDG_CONFIG_HOME="$work/codex-hook-config"
    codex_data="$work/codex-hook-data"
    mkdir "$codex_data"
    cp "$CONTEXT_RAVEN_MIRROR" "$codex_data/mirror.json"
    export CONTEXT_RAVEN_MIRROR="$codex_data/mirror.json"
    export RAVEN_TEST_SEEN_MOVE_LOG="$work/codex-hook-moves"
    unset CODEX_THREAD_ID
    export PLUGIN_ROOT="$repo/plugins/context-raven" CLAUDE_PLUGIN_ROOT="$repo/plugins/context-raven"
    codex_project="$work/codex-hook-project"
    mkdir "$codex_project"
    git init -q "$codex_project"
    cd "$codex_project"
    rm -f "$OPENER_LOG"
    before=$(milliseconds)
    equal seen-codex-hook-silent-handoff '' "$(sh -c "$codex_auto_command" 2>&1)"
    check_request seen-codex-hook-request "$codex_project"
    equal seen-codex-hook-handoff-once 1 "$(grep -c '^contextraven://' "$OPENER_LOG")"
    [ ! -e "$codex_data/agents" ] || fail 'seen-codex-hook-auto-blocking'
    # An unset PLUGIN_ROOT must neither print nor fail.
    for codex_command in "$codex_auto_command" "$codex_seen_command"; do
        code=0
        output=$(PLUGIN_ROOT='' sh -c "$codex_command" 2>&1) || code=$?
        equal seen-codex-hook-empty-root-output '' "$output"
        equal seen-codex-hook-empty-root-exit 0 "$code"
    done
    [ ! -e "$codex_data/agents" ] || fail 'seen-codex-hook-empty-root-wrote'
    equal seen-codex-hook-silent '' "$(sh -c "$codex_seen_command" 2>&1)"
    equal seen-codex-hook-agent-writes 1 "$(grep -Fxc "$codex_data/agents/codex.json" "$RAVEN_TEST_SEEN_MOVE_LOG")"
    equal seen-codex-hook-activity-writes 1 "$(grep -c '/activity/.*\.json$' "$RAVEN_TEST_SEEN_MOVE_LOG")"
    check_seen seen-codex-hook-stamp "$codex_data/agents/codex.json" codex "$codex_manifest" "$codex_project" "$before"
    set -- "$codex_data/activity/"*.json
    equal seen-codex-hook-activity-first-file 1 "$#"
    check_activity seen-codex-hook-activity "$1" "$codex_data/agents/codex.json"
    # Without the hook flag, auto-watch.sh stamps once and its nested watch.sh must not stamp again.
    rm "$RAVEN_TEST_SEEN_MOVE_LOG"
    mkdir "$work/codex-flagless-project"
    git init -q "$work/codex-flagless-project"
    (cd "$work/codex-flagless-project" && CODEX_THREAD_ID=test sh "$codex_scripts/auto-watch.sh" >/dev/null)
    equal seen-auto-watch-flagless-writes 1 "$(grep -Fxc "$codex_data/agents/codex.json" "$RAVEN_TEST_SEEN_MOVE_LOG")"
    rm "$RAVEN_TEST_SEEN_MOVE_LOG"
    touch "$XDG_CONFIG_HOME/context-raven-agent/no-auto-watch"
    equal seen-codex-hook-opt-out '' "$(sh -c "$codex_auto_command")"
    sh -c "$codex_seen_command"
    equal seen-codex-hook-opt-out-writes 1 "$(grep -Fxc "$codex_data/agents/codex.json" "$RAVEN_TEST_SEEN_MOVE_LOG")"
    # Codex on macOS runs a hook in the user's shell (zsh by default), and zsh parses the whole
    # command before it runs any of it: the PowerShell lines after `exit 0` must parse there too.
    for hook_shell in bash zsh; do
        command -v "$hook_shell" >/dev/null 2>&1 || { printf '%s\n' "SKIP Codex hooks in $hook_shell (not installed)"; continue; }
        rm -f "$codex_data/agents/codex.json"
        code=0
        output=$("$hook_shell" -c "$codex_seen_command" 2>&1) || code=$?
        equal "seen-codex-hook-$hook_shell-output" '' "$output"
        equal "seen-codex-hook-$hook_shell-exit" 0 "$code"
        [ -f "$codex_data/agents/codex.json" ] || fail "seen-codex-hook-$hook_shell-stamp"
        code=0
        output=$("$hook_shell" -c "$codex_auto_command" 2>&1) || code=$?
        equal "seen-codex-hook-auto-$hook_shell-exit" 0 "$code"
    done
)
printf '%s\n' 'PASS Codex plugin hooks refresh the agent and project activity once'

(
    # Antigravity (agy 1.5.25, docs embedded in the binary) runs a plugin hook with `sh -c` in the folder
    # that holds hooks.json, sets PLUGIN_ROOT, writes the session as JSON to stdin, and reads JSON from stdout.
    # The project folder is in that JSON (cwd, else workspacePaths), not in the process's working directory.
    # No logged-in session was available, so this runs the hook the way the documentation says it is run.
    agy_manifest="$repo/plugins/context-raven/.antigravity-plugin/plugin.json"
    agy_command=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["context-raven"]["SessionStart"][0]["command"])' \
        "$repo/plugins/context-raven/hooks.json" 2>/dev/null) || fail 'antigravity-hooks-layout'
    agy_data="$work/agy-hook-data"
    mkdir "$agy_data"
    cp "$CONTEXT_RAVEN_MIRROR" "$agy_data/mirror.json"
    export CONTEXT_RAVEN_MIRROR="$agy_data/mirror.json"
    export XDG_CONFIG_HOME="$work/agy-hook-config"
    export RAVEN_TEST_SEEN_MOVE_LOG="$work/agy-hook-moves"
    unset CODEX_THREAD_ID CLAUDE_PLUGIN_ROOT CLAUDECODE
    agy_project="$work/Účty \"agy\" $(printf 'folder\\')"
    mkdir "$agy_project" "$work/agy-other"
    git init -q "$agy_project"
    git init -q "$work/agy-other"
    # The folder the hook starts in is inside a Git repository, so a hook that forgot to leave it would stamp that one.
    agy_plugin_repo="$work/agy-plugin-repo"
    mkdir "$agy_plugin_repo"
    git init -q "$agy_plugin_repo"
    cp -R "$repo/plugins/context-raven" "$agy_plugin_repo/context-raven"
    export PLUGIN_ROOT="$agy_plugin_repo/context-raven"
    cd "$PLUGIN_ROOT"
    agy_payload() {
        python3 -c 'import json,sys; print(json.dumps(dict(hookEventName="SessionStart", conversationId="c1",
            lastUserInput="a \"quote\"", stepIdx=3, toolCall=dict(id="t", args=dict(n=[1, 2.5, True, None])),
            **json.loads(sys.argv[1]))))' "$1"
    }
    agy_run() { printf '%s' "$1" | sh -c "$agy_command" 2>"$work/agy-hook-stderr"; }

    rm -f "$OPENER_LOG"
    before=$(milliseconds)
    payload=$(agy_payload "$(python3 -c 'import json,sys; print(json.dumps(dict(cwd=sys.argv[1], workspacePaths=[sys.argv[2]])))' "$agy_project" "$work/agy-other")")
    code=0
    output=$(agy_run "$payload") || code=$?
    equal antigravity-hook-stdout '{}' "$output"
    equal antigravity-hook-exit 0 "$code"
    equal antigravity-hook-stderr '' "$(cat "$work/agy-hook-stderr")"
    check_request antigravity-hook-request "$agy_project"
    equal antigravity-hook-handoff-once 1 "$(grep -c '^contextraven://' "$OPENER_LOG")"
    check_seen antigravity-hook-stamp "$agy_data/agents/antigravity.json" antigravity "$agy_manifest" "$agy_project" "$before"
    # The record is written once before the JSON is read (no project) and once with the project.
    equal antigravity-hook-agent-writes 2 "$(grep -Fxc "$agy_data/agents/antigravity.json" "$RAVEN_TEST_SEEN_MOVE_LOG")"
    equal antigravity-hook-only-its-client 'antigravity.json' "$(ls -A "$agy_data/agents")"
    set -- "$agy_data/activity/"*.json
    equal antigravity-hook-activity-count 1 "$#"
    check_activity antigravity-hook-activity "$1" "$agy_data/agents/antigravity.json"

    # `|| rem` hides the rest of the command from cmd.exe. Here it must never run: a program of that name
    # (the Remind package has one) could print into the answer, eat the session's JSON or use up the time limit.
    mkdir "$work/agy-rem"
    printf '%s\n' '#!/bin/sh' 'cat' 'echo reminder' 'echo reminder >&2' > "$work/agy-rem/rem"
    chmod +x "$work/agy-rem/rem"
    rm -rf "$agy_data/agents" "$agy_data/activity"
    before=$(milliseconds)
    equal antigravity-hook-rem-output '{}' "$(printf '%s' "$payload" | PATH="$work/agy-rem:$PATH" sh -c "$agy_command" 2>&1)"
    check_seen antigravity-hook-rem-stamp "$agy_data/agents/antigravity.json" antigravity "$agy_manifest" "$agy_project" "$before"

    # Without cwd, the first workspace is the project.
    rm -rf "$agy_data/agents" "$agy_data/activity"
    before=$(milliseconds)
    payload=$(agy_payload "$(python3 -c 'import json,sys; print(json.dumps(dict(workspacePaths=["relative", 7, sys.argv[1]])))' "$work/agy-other")")
    agy_run "$payload" >/dev/null
    check_seen antigravity-hook-workspace-fallback "$agy_data/agents/antigravity.json" antigravity "$agy_manifest" "$work/agy-other" "$before"

    # The first of several workspaces is the project.
    rm -rf "$agy_data/agents" "$agy_data/activity"
    before=$(milliseconds)
    payload=$(agy_payload "$(python3 -c 'import json,sys; print(json.dumps(dict(workspacePaths=sys.argv[1:])))' "$work/agy-other" "$agy_project" "$work/agy-opt-out-unused")")
    agy_run "$payload" >/dev/null
    check_seen antigravity-hook-workspace-first "$agy_data/agents/antigravity.json" antigravity "$agy_manifest" "$work/agy-other" "$before"

    # A symlink followed by ".." names the folder that holds the link's target, not the folder that holds the link.
    mkdir -p "$work/agy-physical/sub" "$work/agy-logical"
    git init -q "$work/agy-physical"
    git init -q "$work/agy-logical"
    ln -s "$work/agy-physical/sub" "$work/agy-logical/link"
    rm -rf "$agy_data/agents" "$agy_data/activity"
    before=$(milliseconds)
    payload=$(agy_payload "$(python3 -c 'import json,sys; print(json.dumps(dict(cwd=sys.argv[1] + "/link/..")))' "$work/agy-logical")")
    agy_run "$payload" >/dev/null
    check_seen antigravity-hook-symlink-dotdot "$agy_data/agents/antigravity.json" antigravity "$agy_manifest" "$work/agy-physical" "$before"

    # Git variables of the caller must not choose the repository: with no usable folder nothing is recorded,
    # with a folder the folder's own repository is.
    git_env() { env GIT_DIR="$work/agy-other/.git" GIT_WORK_TREE="$work/agy-other" sh -c "$agy_command"; }
    rm -rf "$agy_data/agents" "$agy_data/activity"
    rm -f "$OPENER_LOG"
    before=$(milliseconds)
    equal antigravity-hook-git-env-output '{}' "$(printf '%s' '{"cwd":"/nonexistent-folder-for-test"}' | git_env)"
    check_seen antigravity-hook-git-env-no-project "$agy_data/agents/antigravity.json" antigravity "$agy_manifest" '' "$before"
    [ ! -e "$agy_data/activity" ] || fail 'antigravity-hook-git-env-no-project-activity'
    [ ! -e "$OPENER_LOG" ] || fail 'antigravity-hook-git-env-no-project-handoff'
    rm -rf "$agy_data/agents" "$agy_data/activity"
    before=$(milliseconds)
    payload=$(agy_payload "$(python3 -c 'import json,sys; print(json.dumps(dict(cwd=sys.argv[1])))' "$agy_project")")
    printf '%s' "$payload" | git_env >/dev/null
    check_seen antigravity-hook-git-env-project "$agy_data/agents/antigravity.json" antigravity "$agy_manifest" "$agy_project" "$before"
    # The handoff asks Git too: a project not asked for yet is sent although the variables name another one.
    mkdir "$work/agy-git-env"
    git init -q "$work/agy-git-env"
    rm -f "$OPENER_LOG"
    printf '{"cwd":"%s"}' "$work/agy-git-env" | git_env >/dev/null
    [ -s "$OPENER_LOG" ] || fail 'antigravity-hook-git-env-handoff'
    check_request antigravity-hook-git-env-request "$work/agy-git-env"

    # The JSON may arrive late or never. The record must not wait for it, and the hook must end when the pipe closes.
    rm -rf "$agy_data/agents" "$agy_data/activity"
    before=$(milliseconds)
    mkfifo "$work/agy-pipe"
    exec 7<>"$work/agy-pipe"
    # A git that logs each call and then runs the real one: the first record must not ask Git for a project
    # (Git can block on its own configuration, and the host stops the hook after 10 seconds).
    mkdir "$work/agy-fakegit"
    printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$*" >> "$AGY_GIT_LOG"' 'exec "$AGY_REAL_GIT" "$@"' > "$work/agy-fakegit/git"
    chmod +x "$work/agy-fakegit/git"
    # The hook must not inherit the write end, or closing it here would not end the input.
    env PATH="$work/agy-fakegit:$PATH" AGY_GIT_LOG="$work/agy-git-log" AGY_REAL_GIT="$(command -v git)" \
        sh -c "$agy_command" 7>&- <"$work/agy-pipe" >"$work/agy-pipe-output" 2>&1 &
    agy_pid=$!
    waited=0
    while [ ! -s "$agy_data/agents/antigravity.json" ] && [ "$waited" -lt 25 ]; do sleep 0.2; waited=$((waited + 1)); done
    [ -s "$agy_data/agents/antigravity.json" ] || fail 'antigravity-hook-open-pipe-record: no record within 5 seconds'
    kill -0 "$agy_pid" 2>/dev/null || fail 'antigravity-hook-open-pipe-running: the hook ended before the pipe closed'
    [ ! -s "$work/agy-git-log" ] || fail "antigravity-hook-open-pipe-no-git: the first record called git: $(cat "$work/agy-git-log")"
    check_seen antigravity-hook-open-pipe "$agy_data/agents/antigravity.json" antigravity "$agy_manifest" '' "$before"
    exec 7>&-
    wait "$agy_pid"
    equal antigravity-hook-open-pipe-output '{}' "$(cat "$work/agy-pipe-output")"
    check_seen antigravity-hook-open-pipe-closed "$agy_data/agents/antigravity.json" antigravity "$agy_manifest" '' "$before"

    # The hook reads at most 64 KB: the parser needs minutes for a megabyte, and the host stops the hook after 10 seconds.
    # A longer message loses the project for that session and keeps the record.
    rm -rf "$agy_data/agents" "$agy_data/activity"
    rm -f "$OPENER_LOG"
    before=$(milliseconds)
    payload=$(python3 -c 'import json,sys; print(json.dumps(dict(cwd=sys.argv[1], lastUserInput="x" * 70000)))' "$agy_project")
    equal antigravity-hook-oversize-output '{}' "$(agy_run "$payload")"
    [ $(($(milliseconds) - before)) -lt 8000 ] || fail 'antigravity-hook-oversize-deadline'
    check_seen antigravity-hook-oversize-stamp "$agy_data/agents/antigravity.json" antigravity "$agy_manifest" '' "$before"
    [ ! -e "$agy_data/activity" ] || fail 'antigravity-hook-oversize-activity'
    [ ! -e "$OPENER_LOG" ] || fail 'antigravity-hook-oversize-handoff'

    # A payload that names no usable folder still stamps the client, and must not stamp the plugin's own repository.
    # "skills" exists inside the plugin folder, so a relative path would be followed there.
    for bad in '' 'not json' '{"cwd":"relative"}' '{"cwd":"skills"}' '{"cwd":null,"workspacePaths":[]}' \
        '{"cwd":"/nonexistent-folder-for-test"}' "{\"cwd\":\"$work/agy-other\",\"cwd\":\"$work/agy-other\"}"; do
        rm -rf "$agy_data/agents" "$agy_data/activity"
        before=$(milliseconds)
        code=0
        output=$(agy_run "$bad") || code=$?
        equal antigravity-hook-bad-input-output '{}' "$output"
        equal antigravity-hook-bad-input-exit 0 "$code"
        check_seen antigravity-hook-bad-input-stamp "$agy_data/agents/antigravity.json" antigravity "$agy_manifest" '' "$before"
        [ ! -e "$agy_data/activity" ] || fail 'antigravity-hook-bad-input-activity'
    done

    # The opt-out stops the handoff and not the stamp.
    touch "$XDG_CONFIG_HOME/context-raven-agent/no-auto-watch"
    rm -f "$OPENER_LOG"
    rm -rf "$agy_data/agents"
    mkdir "$work/agy-opt-out"
    git init -q "$work/agy-opt-out"
    payload=$(agy_payload "$(python3 -c 'import json,sys; print(json.dumps(dict(cwd=sys.argv[1])))' "$work/agy-opt-out")")
    equal antigravity-hook-opt-out-stdout '{}' "$(agy_run "$payload")"
    [ ! -e "$OPENER_LOG" ] || fail 'antigravity-hook-opt-out-handoff'
    [ -f "$agy_data/agents/antigravity.json" ] || fail 'antigravity-hook-opt-out-stamp'
)
printf '%s\n' 'PASS Antigravity plugin hook reads the project from the session JSON, stamps the agent and hands off silently'

python3 "$fixtures/feedback_server.py" "$work/ready" "$work/requests" &
server_pid=$!
for _ in 1 2 3 4 5; do
    [ -s "$work/ready" ] && break
    sleep 1
done
[ -s "$work/ready" ] || fail 'feedback-server did not bind a port'
server_url="http://127.0.0.1:$(cat "$work/ready")"
: > "$work/requests"
image="$work/image ;,\" name.png"
printf '\211PNG\r\n\032\nimage-fixture' > "$image"
message='@/etc/hosts'
email='tester@example.invalid'
request_count() { awk -v request="$1" 'index($0, "\"" request "\"") { n++ } END { print n + 0 }' "$work/requests"; }

claude_manifest="$repo/plugins/context-raven/.claude-plugin/plugin.json"
claude_version=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$claude_manifest")
manual_plugin="$claude_version · unknown"
code=0
summary=$(CONTEXT_RAVEN_SEEN_CLIENT= CLAUDECODE=1 "$scripts/feedback.sh" \
    --endpoint "$server_url/no-consent/200" --message "$message" --email "$email" --image "$image") || code=$?
equal feedback-before-consent-requests 0 "$(request_count /no-consent/200)"
equal feedback-consent-exit 3 "$code"
contains feedback-preview-message "$message" "$summary"
contains feedback-preview-email "Email: $email" "$summary"
contains feedback-preview-version 'Version: 12.34.56' "$summary"
contains feedback-preview-platform 'Platform: Darwin 2834-fixture' "$summary"
printf '%s\n' "$summary" | grep -Fx "Plugin: $manual_plugin" >/dev/null || fail 'feedback-preview-plugin'
contains feedback-preview-image "$image (image/png)" "$summary"
code=0
"$scripts/feedback.sh" --yes --endpoint "$server_url/invalid-input/200" --message "$message" --email "$email" \
    --image "$note" >/dev/null 2>&1 || code=$?
equal feedback-unsupported-image 2 "$code"
equal feedback-invalid-input-requests 0 "$(request_count /invalid-input/200)"
code=0
"$scripts/feedback.sh" --yes --endpoint "$server_url/invalid-email/200" --message "$message" \
    >/dev/null 2>&1 || code=$?
equal feedback-missing-email 2 "$code"
equal feedback-missing-email-requests 0 "$(request_count /invalid-email/200)"
long=$(awk 'BEGIN { for (i = 0; i < 4001; i++) printf "x" }')
code=0
"$scripts/feedback.sh" --yes --endpoint "$server_url/invalid-length/200" --message "$long" --email "$email" \
    >/dev/null 2>&1 || code=$?
equal feedback-message-limit 2 "$code"
equal feedback-message-limit-requests 0 "$(request_count /invalid-length/200)"
dd if=/dev/zero of="$work/big.png" bs=1048576 count=11 2>/dev/null
code=0
"$scripts/feedback.sh" --endpoint "$server_url/oversized/200" --yes --message "$message" --email "$email" \
    --image "$work/big.png" >/dev/null 2>&1 || code=$?
equal feedback-image-size 2 "$code"
equal feedback-image-size-requests 0 "$(request_count /oversized/200)"
set --
for _ in 1 2 3 4 5 6 7 8 9 10 11; do set -- "$@" --image "$image"; done
code=0
"$scripts/feedback.sh" --endpoint "$server_url/too-many/200" --yes --message "$message" --email "$email" \
    "$@" >/dev/null 2>&1 || code=$?
equal feedback-image-count 2 "$code"
equal feedback-image-count-requests 0 "$(request_count /too-many/200)"

code=0
response=$(CONTEXT_RAVEN_SEEN_CLIENT= CLAUDECODE=1 "$scripts/feedback.sh" --yes --endpoint "$server_url/submit/200" \
    --message "$message" --email "$email" --image "$image") || code=$?
equal feedback-success-exit 0 "$code"
contains feedback-success 'HTTP 200' "$response"
contains feedback-success-message 'Feedback sent.' "$response"
equal feedback-success-count 1 "$(request_count /submit/200)"
python3 "$fixtures/check_feedback.py" "$work/requests" 'Darwin 2834-fixture' "$image" "$message" '12.34.56' \
    /submit/200 "$manual_plugin"

feedback_plugin="$work/feedback-plugin"
feedback_scripts="$feedback_plugin/skills/context-raven/scripts"
mkdir -p "$feedback_scripts" "$feedback_plugin/.claude-plugin" "$feedback_plugin/.codex-plugin"
cp "$scripts/feedback.sh" "$scripts/status.sh" "$feedback_scripts/"
cp "$claude_manifest" "$feedback_plugin/.claude-plugin/plugin.json"
codex_version=97.65.43
[ "$codex_version" != "$claude_version" ] || fail 'feedback-fixture versions must differ'
printf '{"name":"context-raven","version":"%s"}\n' "$codex_version" > "$feedback_plugin/.codex-plugin/plugin.json"
CONTEXT_RAVEN_SEEN_CLIENT=codex "$feedback_scripts/feedback.sh" --yes --endpoint "$server_url/submit-codex/200" \
    --message "$message" --email "$email" --image "$image" >/dev/null || fail 'feedback-codex-send'
python3 "$fixtures/check_feedback.py" "$work/requests" 'Darwin 2834-fixture' "$image" "$message" '12.34.56' \
    /submit-codex/200 "$codex_version · codex"

no_manifest_scripts="$work/feedback-without-manifests/skills/context-raven/scripts"
mkdir -p "$no_manifest_scripts"
cp "$scripts/feedback.sh" "$scripts/status.sh" "$no_manifest_scripts/"
CONTEXT_RAVEN_SEEN_CLIENT= CLAUDECODE=1 "$no_manifest_scripts/feedback.sh" --yes \
    --endpoint "$server_url/submit-no-manifest/200" --message "$message" --email "$email" --image "$image" >/dev/null ||
    fail 'feedback-no-manifest-send'
python3 "$fixtures/check_feedback.py" "$work/requests" 'Darwin 2834-fixture' "$image" "$message" '12.34.56' \
    /submit-no-manifest/200 'unknown · unknown'

for http in 429 503 400 200-invalid; do
    code=0
    response=$("$scripts/feedback.sh" --yes --endpoint "$server_url/errors/$http" \
        --message "$message" --email "$email") || code=$?
    equal "feedback-$http-request-count" 1 "$(request_count "/errors/$http")"
    equal "feedback-$http-exit" 1 "$code"
    contains "feedback-$http-status" "HTTP ${http%%-*}" "$response"
    case "$http" in
        429|503) contains "feedback-$http-later" 'try again later' "$response" ;;
        400) contains feedback-server-message 'Use a "reply-to" address, then retry.' "$response" ;;
        200-invalid) contains feedback-server-rejected 'Rejected.' "$response" ;;
    esac
done
printf '%s\n' 'PASS feedback consent, limits, HTTP results and request counts'

if command -v pwsh >/dev/null 2>&1; then
    pwsh -NoLogo -NoProfile -File "$repo/tests/windows.ps1" -Endpoint "$server_url" -RequestLog "$work/requests"
else
    printf '%s\n' 'SKIP PowerShell (pwsh unavailable)'
fi
if command -v claude >/dev/null 2>&1; then
    CLAUDE_CONFIG_DIR="$work/claude" claude plugin test "$repo/plugins/context-raven"
else
    printf '%s\n' 'SKIP View row (Claude Code unavailable)'
fi
if [ "$(command -p uname -s)" != Darwin ]; then
    printf '%s\n' 'SKIP Codex Markdown tests (requires macOS)'
elif [ ! -x /usr/bin/perl ]; then
    printf '%s\n' 'SKIP Codex Markdown tests (/usr/bin/perl unavailable)'
else
    OPENER_LOG="$work/codex-offer-opener" python3 "$repo/tests/codex-offer.py"
    if command -v node >/dev/null 2>&1; then
        node "$repo/tests/codex-card.cjs"
    else
        printf '%s\n' 'SKIP Codex Markdown card (node unavailable)'
    fi
fi
# Close the test server and remove the fixtures before validating repository JSON.
cleanup
trap - 0
python3 "$fixtures/manifests.py" "$repo"
printf '%s\n' 'PASS tests/run.sh'
