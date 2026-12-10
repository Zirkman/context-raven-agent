#!/bin/sh
set -eu

repo=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
scripts="$repo/plugins/context-raven/skills/context-raven/scripts"
fixtures="$repo/tests/fixtures"
work=$(mktemp -d "${TMPDIR:-/tmp}/context-raven-test.XXXXXXXX")
work=$(CDPATH='' cd -- "$work" && pwd -P)
server_url=
server_pid=
cleanup() {
    if [ -n "$server_url" ]; then
        curl -q --silent --noproxy '*' --max-time 2 "$server_url/stop" >/dev/null || :
    fi
    if [ -n "$server_pid" ]; then wait "$server_pid" || :; fi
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
export RAVEN_TEST_KERNEL=Darwin
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
mkdir -p "$HOME/Applications/Context Raven.app" "$work/bin"
for command in open xdg-open; do
    cat > "$work/bin/$command" <<'STUB'
#!/bin/sh
case "${1-}" in -Ra) exit 0 ;; esac
printf '%s\n' "${0##*/}" "$@" >> "$OPENER_LOG"
[ "${RAVEN_TEST_HANDOFF_FAIL:-}" != 1 ]
STUB
done
cat > "$work/bin/uname" <<'STUB'
#!/bin/sh
case "$1" in
    -s) printf '%s\n' "$RAVEN_TEST_KERNEL" ;;
    -sr) printf '%s\n' "$RAVEN_TEST_KERNEL 2834-fixture" ;;
esac
STUB
cat > "$work/bin/defaults" <<'STUB'
#!/bin/sh
[ "$1" = read ] && [ "$3" = CFBundleShortVersionString ] && printf '%s\n' '12.34.56'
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

special="$work/Účty 2026 #&%+ '\""
mkdir "$special"
expected_prefix=$(python3 -c 'from urllib.parse import quote; import sys; print(quote(sys.argv[1], safe=""))' "$work")
expected_url="contextraven://watch?path=${expected_prefix}%2F%C3%9A%C4%8Dty%202026%20%23%26%25%2B%20%27%22"
equal watch-url "$expected_url" "$("$scripts/watch.sh" --print-url "$special")"
equal watch-suppressed 'This folder is watched.' "$("$scripts/watch.sh" --print-url "$work/a/b")"
equal watch-suppressed-inside "This folder is inside the watched folder $work/a/b." \
    "$("$scripts/watch.sh" --print-url "$work/a/b/child")"
equal watch-reveal "contextraven://watch?path=${expected_prefix}%2Fa%2Fb" \
    "$("$scripts/watch.sh" --print-url --reveal "$work/a/b")"
[ ! -e "$OPENER_LOG" ] || fail 'watch-print opened a link'

for path in / // "$HOME" "$work/missing" "$work/$newline_dir" "$app_default_mirror"; do
    code=0
    output=$("$scripts/watch.sh" --print-url "$path" 2>&1) || code=$?
    label=${path##*/}
    case "$label" in *break) label=newline ;; esac
    equal "watch-refuse ${label:-root}" 2 "$code"
    case "$output" in *contextraven://*) fail "watch-refuse opened or printed a URL for $label" ;; esac
done
contains watch-handoff 'will ask' "$("$scripts/watch.sh" "$special")"
equal watch-open-args "$(printf 'open\n%s' "$expected_url")" "$(cat "$OPENER_LOG")"
rm "$OPENER_LOG"
RAVEN_TEST_KERNEL=Linux RAVEN_TEST_HANDLER=raven.desktop "$scripts/watch.sh" "$special" >/dev/null
equal watch-xdg-open "$(printf 'xdg-open\n%s' "$expected_url")" "$(cat "$OPENER_LOG")"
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
rm "$OPENER_LOG"
printf '%s\n' 'PASS installed marker write, reuse and invalidation'

sh "$repo/tests/install.sh" "$scripts" "$work" || exit "$?"

git init -q "$work/project"
git init -q "$work/a/b"
mkdir "$work/project/child"
export XDG_CONFIG_HOME="$work/hook-config"
config="$XDG_CONFIG_HOME/context-raven-agent"
# The test tree itself lives in a temp folder; name a root nothing is under, except in auto-temp.
export CONTEXT_RAVEN_TEMP_ROOTS=/nonexistent-temp-root
run_hook() { (cd "$1" && "$scripts/auto-watch.sh"); }
equal auto-no-flag '' "$(run_hook "$work/project")"
[ ! -e "$config" ] || fail 'auto-no-flag created state'
mkdir -p "$config"
equal auto-no-flag-existing-config '' "$(run_hook "$work/project")"
touch "$config/auto-watch"
git init -q "$HOME"
equal auto-home '' "$(run_hook "$HOME")"
equal auto-subdir '' "$(run_hook "$work/project/child")"
equal auto-not-git '' "$(run_hook "$work/unwatched")"
equal auto-watched '' "$(run_hook "$work/a/b")"
equal auto-inside '' "$(git init -q "$work/a/b/child" && run_hook "$work/a/b/child")"
equal auto-unknown '' "$(CONTEXT_RAVEN_MIRROR="$work/absent" run_hook "$work/project")"
equal auto-app-missing '' "$(RAVEN_TEST_KERNEL=Linux run_hook "$work/project")"
equal auto-temp '' "$(CONTEXT_RAVEN_TEMP_ROOTS="/nonexistent-temp-root $work" run_hook "$work/project")"
[ ! -e "$OPENER_LOG" ] && [ ! -e "$config/asked" ] || fail 'auto-ineligible left a request'
hook_command=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hooks"]["SessionStart"][0]["hooks"][0]["command"])' \
    "$repo/plugins/context-raven/hooks/hooks.json")
equal auto-codex-guard '' "$(cd "$work/project" &&
    PLUGIN_ROOT="$repo/plugins/context-raven" CLAUDE_PLUGIN_ROOT="$repo/plugins/context-raven" sh -c "$hook_command")"
[ ! -e "$OPENER_LOG" ] || fail 'auto-codex-guard opened the link'
equal auto-first 'Context Raven can ask to watch this project.' "$(cd "$work/project" &&
    PLUGIN_ROOT='' CLAUDE_PLUGIN_ROOT="$repo/plugins/context-raven" sh -c "$hook_command")"
equal auto-asked-file "$work/project" "$(cat "$config/asked")"
equal auto-second '' "$(run_hook "$work/project")"
equal auto-request-count 1 "$(grep -c '^contextraven://' "$OPENER_LOG")"
# Diagnostic mode widens an enabled hook to temp folders and never enables it alone.
git init -q "$work/diag"
rm "$config/auto-watch"
touch "$config/auto-watch-diagnostic"
equal auto-diagnostic-alone '' "$(CONTEXT_RAVEN_TEMP_ROOTS="/nonexistent-temp-root $work" run_hook "$work/diag")"
touch "$config/auto-watch"
equal auto-temp-diagnostic 'Context Raven can ask to watch this project.' \
    "$(CONTEXT_RAVEN_TEMP_ROOTS="/nonexistent-temp-root $work" run_hook "$work/diag")"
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
python3 "$fixtures/manifests.py" "$repo"
printf '%s\n' 'PASS tests/run.sh'
