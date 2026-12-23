#!/bin/sh

exec 2>/dev/null
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || exit 0
# shellcheck source=status.sh
. "$script_dir/status.sh"
# Inherited Git variables would point Git at another repository than the session's folder.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
if [ "${1-}" = --hook-input ]; then
    # Antigravity runs a plugin hook in the plugin's own folder and sends the session's working
    # folder as JSON on stdin.
    # Record the client first, with no project and no call to Git: the JSON can arrive late or never.
    raven_write_seen "$script_dir" --no-project >/dev/null 2>&1 || :
    # No usable project: nothing else to do. -P resolves a symlink before a following "..".
    project=$(head -c 65536 | raven_json hook-input) && [ -n "$project" ] && cd -P -- "$project" || exit 0
fi
# The SessionStart stamp runs in its own hook command (async in Claude Code).
[ "${CONTEXT_RAVEN_AUTO_WATCH_HOOK:-}" = 1 ] || raven_write_seen "$script_dir" >/dev/null 2>&1 || :

if [ "${1-}" = --help ]; then
    printf '%s\n' 'Usage: auto-watch.sh (SessionStart hook; uses the current directory)'
    exit 0
fi
config="${XDG_CONFIG_HOME:-$HOME/.config}/context-raven-agent"
asked="$config/asked"
migrated="$config/auto-watch-migrated"
lock="$config/asked.lock"

lock_asked() {
    mkdir -p "$config" || exit 0
    mkdir "$lock" || exit 0
    trap 'rmdir "$lock"' 0
    trap 'exit 0' 1 2 15
}

# An existing ledger without the old opt-in marker means auto-watch was turned off.
legacy_opt_out() {
    [ -f "$asked" ] && [ ! -f "$config/auto-watch" ] && [ ! -f "$migrated" ]
}

raven_inactive_removed() (
    mirror=$(raven_mirror_path)
    [ -n "$mirror" ] || exit 1
    list="$(dirname -- "$mirror")/inactive-removed.json"
    [ -f "$list" ] || exit 1
    # Read at most one byte beyond the limit. Keep read and decode errors in the parser input.
    roots=$({
        { head -c 65537 "$list" || printf '\001'; } | LC_ALL=C iconv -f UTF-8 -t UTF-8 || printf '\001'
        printf '.'
    } | LC_ALL=C tr '\000' '\001' | raven_json inactive-removed) || exit 1
    [ -n "$roots" ] || exit 1
    while IFS= read -r candidate; do
        [ "$(raven_dir "$candidate")" != "$1" ] || exit 0
    done <<EOF
$roots
EOF
    exit 1
)

if git_dir=$(git rev-parse --git-dir && printf '.'); then
    raven_git_dirs "${git_dir%"$raven_nl".}" || exit 0
    [ "$git_dir" = "$common_dir" ] || exit 0
fi
if legacy_opt_out; then
    lock_asked
    if legacy_opt_out; then
        (umask 077; set -C; : > "$config/no-auto-watch") || [ -f "$config/no-auto-watch" ] || exit 0
        (umask 077; touch "$migrated")
    fi
    exit 0
fi
[ ! -f "$config/no-auto-watch" ] || exit 0

dir=$(raven_dir .) || exit 0
root=$(raven_git_root) || exit 0
[ "$root" = "$dir" ] || exit 0
raven_watchable_dir "$dir" || exit 0
# Throwaway repositories (an agent's scratchpad, a test fixture) live under temp folders.
# Watching one would leave a folder in the app that disappears on the next cleanup.
# Diagnostic mode, which the user turns on to see what agents work on, watches them too.
if [ ! -f "$config/auto-watch-diagnostic" ]; then
    temp_roots=${CONTEXT_RAVEN_TEMP_ROOTS-"/tmp /private/tmp /var/folders /private/var/folders ${TMPDIR%/}"}
    for temp_root in $temp_roots; do
        case "$dir/" in "$temp_root"/*) exit 0 ;; esac
    done
fi
version=$(raven_app_version)
printf '%s\n' "$version" | LC_ALL=C awk -F '[.+-]' '
    /^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.-]+)?(\+[A-Za-z0-9.-]+)?$/ {
        supported = $1 > 0 || $2 > 1 || ($2 == 1 && ($3 > 15 ||
            ($3 == 15 && $0 !~ /^[0-9]+\.[0-9]+\.[0-9]+-/)))
    }
    END { exit (NR != 1 || !supported) }
' || exit 0
# An inactive mirror entry wakes through the session activity record.
status=$(CONTEXT_RAVEN_AUTO_WATCH_HOOK=1 raven_status_main "$dir")
case "$status" in 'status=not-watched '*) ;; *) exit 0 ;; esac

# A second session can reach this point before the first app handoff.
lock_asked
append=true
if [ -e "$asked" ]; then
    grep -F -x -q -e "$dir" "$asked"
    case $? in
        0) raven_inactive_removed "$dir" || exit 0; append=false ;;
        1) ;;
        *) exit 0 ;;
    esac
fi
# Record the migration before creating a ledger under the new default.
[ -f "$migrated" ] || (umask 077; touch "$migrated") || exit 0
if "$append"; then printf '%s\n' "$dir" >> "$asked" || exit 0; fi
rmdir "$lock" || exit 0
trap - 0 1 2 15

# This invocation or the separate Claude hook already records the session.
if CONTEXT_RAVEN_AUTO_WATCH_HOOK=1 "$script_dir/watch.sh" "$dir" >/dev/null; then
    printf '%s\n' 'Sent the project folder to Context Raven.'
fi
exit 0
