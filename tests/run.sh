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
mkdir -p "$HOME/Applications/Context Raven.app" "$work/bin"
for command in open xdg-open; do
    cat > "$work/bin/$command" <<'STUB'
#!/bin/sh
case "${1-}" in
    -Ra) exit 0 ;;
    contextraven://watch\?*) python3 "$WATCH_FIXTURE" capture "$1" || exit 1 ;;
esac
printf '%s\n' "${0##*/}" "$@" >> "$OPENER_LOG"
[ "${RAVEN_TEST_HANDOFF_FAIL:-}" != 1 ]
STUB
done
cat > "$work/bin/mv" <<'STUB'
#!/bin/sh
case "${4-}" in
    */watch-requests/*.json)
        if [ -f "$3" ] && [ ! -e "$4" ] && [ "${3%/*}" = "${4%/*}" ]; then
            printf '%s\n' staged >> "$WATCH_RENAME_LOG"
        fi
        [ "${RAVEN_TEST_REQUEST_MOVE_FAIL:-}" != 1 ] || exit 1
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
equal watch-reveal "contextraven://watch?path=${expected_prefix}%2Fa%2Fb" \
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
    equal "watch-reveal-$covered" "$(printf 'open\ncontextraven://watch?path=%s%s' "$expected_prefix" "$suffix")" \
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
equal watch-opener open "$(first < "$OPENER_LOG")"
check_request watch-request "$special"
equal watch-request-atomic staged "$(cat "$WATCH_RENAME_LOG" 2>/dev/null || :)"
rm "$requests/"*.json "$OPENER_LOG"

CONTEXT_RAVEN_MIRROR='' "$scripts/watch.sh" "$special" >/dev/null
check_request watch-default-request "$special"
rm "$default_requests/"*.json "$OPENER_LOG"

RAVEN_TEST_KERNEL=Linux RAVEN_TEST_HANDLER=raven.desktop "$scripts/watch.sh" "$special" >/dev/null
equal watch-xdg-open xdg-open "$(first < "$OPENER_LOG")"
check_request watch-linux-request "$special"
rm "$requests/"*.json "$OPENER_LOG"

RAVEN_TEST_REQUEST_MOVE_FAIL=1 "$scripts/watch.sh" "$special" >/dev/null
equal watch-write-failure-opener open "$(first < "$OPENER_LOG")"
equal watch-write-failure "$expected_url" "$(sed -n '2p' "$OPENER_LOG")"
[ -z "$(ls -A "$requests")" ] || fail 'watch-write-failure-leftover'
rm "$OPENER_LOG"
RAVEN_TEST_KERNEL=Linux RAVEN_TEST_HANDLER=raven.desktop CONTEXT_RAVEN_MIRROR='' "$scripts/watch.sh" "$special" >/dev/null
equal watch-linux-no-mirror "$(printf 'xdg-open\n%s' "$expected_url")" "$(cat "$OPENER_LOG")"
[ -z "$(ls -A "$default_requests")" ] || fail 'watch-linux-no-mirror-request'
rm "$OPENER_LOG"
rmdir "$requests"
RAVEN_TEST_KERNEL=Linux "$scripts/watch.sh" "$special" >/dev/null
equal watch-app-missing-opener xdg-open "$(first < "$OPENER_LOG")"
equal watch-app-missing "$expected_url" "$(sed -n '2p' "$OPENER_LOG")"
[ ! -e "$requests" ] || fail 'watch-app-missing-request'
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

hook_command=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hooks"]["SessionStart"][0]["hooks"][0]["command"])' \
    "$repo/plugins/context-raven/hooks/hooks.json")
equal auto-codex-guard '' "$(cd "$work/project" &&
    PLUGIN_ROOT="$repo/plugins/context-raven" CLAUDE_PLUGIN_ROOT="$repo/plugins/context-raven" sh -c "$hook_command")"
[ ! -e "$OPENER_LOG" ] || fail 'auto-codex-guard opened the link'
export XDG_CONFIG_HOME="$work/fresh-hook-config"
config="$XDG_CONFIG_HOME/context-raven-agent"
equal auto-default 'Sent the project folder to Context Raven.' "$(cd "$work/project" &&
    GIT_COMMON_DIR=./.git RAVEN_TEST_APP_VERSION=0.1.15 \
    PLUGIN_ROOT='' CLAUDE_PLUGIN_ROOT="$repo/plugins/context-raven" sh -c "$hook_command")"
check_request auto-request "$work/project"
equal auto-asked-file "$work/project" "$(cat "$config/asked")"
equal auto-second '' "$(run_hook "$work/project")"
[ ! -e "$config/no-auto-watch" ] || fail 'auto-fresh-repeat was opted out'
equal auto-request-count 1 "$(grep -c '^contextraven://' "$OPENER_LOG")"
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

code=0
summary=$("$scripts/feedback.sh" --endpoint "$server_url/no-consent/200" --message "$message" \
    --email "$email" --image "$image") || code=$?
equal feedback-before-consent-requests 0 "$(request_count /no-consent/200)"
equal feedback-consent-exit 3 "$code"
contains feedback-preview-message "$message" "$summary"
contains feedback-preview-email "Email: $email" "$summary"
contains feedback-preview-version 'Version: 12.34.56' "$summary"
contains feedback-preview-platform 'Platform: Darwin 2834-fixture' "$summary"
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
response=$("$scripts/feedback.sh" --yes --endpoint "$server_url/submit/200" \
    --message "$message" --email "$email" --image "$image") || code=$?
equal feedback-success-exit 0 "$code"
contains feedback-success 'HTTP 200' "$response"
contains feedback-success-message 'Feedback sent.' "$response"
equal feedback-success-count 1 "$(request_count /submit/200)"
python3 "$fixtures/check_feedback.py" "$work/requests" 'Darwin 2834-fixture' "$image" "$message" '12.34.56' /submit/200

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
# Close the test server and remove the fixtures before validating repository JSON.
cleanup
trap - 0
python3 "$fixtures/manifests.py" "$repo"
printf '%s\n' 'PASS tests/run.sh'
