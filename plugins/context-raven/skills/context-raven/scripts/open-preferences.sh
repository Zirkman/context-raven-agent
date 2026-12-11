#!/bin/sh

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || exit 1
. "$script_dir/status.sh"

if [ "$#" -eq 1 ] && [ "$1" = --help ]; then
    printf '%s\n' 'Usage: open-preferences.sh [<kind> on|off]'
    exit 0
fi

mirror=$(raven_mirror_path)
if [ ! -f "$mirror" ]; then
    printf '%s\n' 'Start Context Raven to make the file-opening settings available.' >&2
    exit 1
fi
kinds=$(raven_json open-kinds 2>/dev/null < "$mirror") || {
    printf '%s\n' 'Update or start Context Raven to make the file-opening settings available.' >&2
    exit 1
}
preferences=$(dirname -- "$mirror")/open-preferences.json

known_kind() {
    case "$1" in *"$raven_nl"*) return 1 ;; esac
    printf '%s\n' "$kinds" | grep -Fxqe "$1"
}

if [ "$#" -ne 0 ]; then
    if [ "$#" -ne 2 ] || { [ "$2" != on ] && [ "$2" != off ]; } || ! known_kind "$1"; then
        printf '%s\n' 'Use <kind> on|off. Valid kinds:' "$kinds" >&2
        exit 2
    fi
fi

read_preferences() {
    read_status=0
    if [ -f "$preferences" ]; then
        RAVEN_OPEN_KINDS=$kinds RAVEN_OPEN_STATE=${2-} raven_json open-preferences "${1-}" 2>/dev/null < "$preferences" && return 0
        read_status=$?
    elif [ -e "$preferences" ] || [ -L "$preferences" ]; then
        read_status=1
    fi
    if [ "$#" -ne 0 ] && [ "$read_status" -ne 0 ]; then return "$read_status"; fi
    printf '%s\n' '{"version":1,"off":[]}' |
        RAVEN_OPEN_KINDS=$kinds RAVEN_OPEN_STATE=${2-} raven_json open-preferences "${1-}"
}

if [ "$#" -ne 0 ]; then
    json=$(read_preferences "$1" "$2") || case $? in
        3) printf '%s\n' 'Update the Context Raven plugin to change file-opening settings.' >&2; exit 1 ;;
        *) printf 'Could not read file-opening settings. Remove %s to reset them.\n' "$preferences" >&2; exit 1 ;;
    esac
    if ! (
        umask 077
        tmp=$(mktemp "${preferences%/*}/.open-preferences.XXXXXXXX") || exit 1
        trap 'rm -f -- "$tmp"' 0
        trap 'exit 1' 1 2 15
        printf '%s\n' "$json" > "$tmp" || exit 1
        [ ! -d "$preferences" ] || exit 1
        mv -f -- "$tmp" "$preferences"
    ) 2>/dev/null; then
        printf '%s\n' 'Could not save file-opening settings.' >&2
        exit 1
    fi
fi
read_preferences
