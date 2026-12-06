#!/bin/sh

if [ "${1-}" = --help ]; then
    printf '%s\n' 'Usage: auto-watch.sh (SessionStart hook; uses the current directory)'
    exit 0
fi
exec 2>/dev/null
config="${XDG_CONFIG_HOME:-$HOME/.config}/context-raven-agent"
[ -f "$config/auto-watch" ] || exit 0

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || exit 0
# shellcheck source=status.sh
. "$script_dir/status.sh"
dir=$(raven_dir .) || exit 0
root=$(git rev-parse --show-toplevel) || exit 0
[ "$root" = "$dir" ] || exit 0
raven_watchable_dir "$dir" || exit 0
status=$(raven_status_main "$dir")
case "$status" in 'status=not-watched '*) ;; *) exit 0 ;; esac

# A second session can reach this point before the first app handoff.
lock="$config/asked.lock"
mkdir "$lock" || exit 0
trap 'rmdir "$lock"' 0
trap 'exit 0' 1 2 15
asked="$config/asked"
if [ -e "$asked" ]; then
    grep -F -x -q -e "$dir" "$asked"
    [ "$?" -eq 1 ] || exit 0
fi
printf '%s\n' "$dir" >> "$asked" || exit 0
rmdir "$lock" || exit 0
trap - 0 1 2 15

if "$script_dir/watch.sh" "$dir" >/dev/null; then
    printf '%s\n' 'Context Raven can ask to watch this project.'
fi
exit 0
