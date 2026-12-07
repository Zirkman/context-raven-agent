#!/bin/sh

usage() {
    printf '%s\n' 'Usage: open.sh <file>'
}
if [ "${1-}" = --help ]; then usage; exit 0; fi
if [ "$#" -ne 1 ]; then usage >&2; exit 2; fi
case "$1" in /*) file=$1 ;; *) file=$PWD/$1 ;; esac
if [ ! -f "$file" ]; then
    printf '%s\n' 'Use an existing file.' >&2
    exit 2
fi

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
# shellcheck source=status.sh
. "$script_dir/status.sh"
handoff() {
    case "$(uname -s)" in
        Darwin) open -a "$raven_app" "$file" ;;
        *)
            handler=$(raven_linux_handler) || return 1
            mime=$(xdg-mime query filetype "$file") || return 1
            if [ "$handler" != "$(xdg-mime query default "$mime")" ]; then
                printf '%s\n' 'Context Raven is not the default app for this file type.' >&2
                return 1
            fi
            xdg-open "$file"
            ;;
    esac
}
if ! handoff; then
    raven_app_marker remove || :
    exit 1
fi
