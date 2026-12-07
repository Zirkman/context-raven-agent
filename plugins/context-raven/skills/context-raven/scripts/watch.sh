#!/bin/sh

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
# shellcheck source=status.sh
. "$script_dir/status.sh"

usage() {
    printf '%s\n' 'Usage: watch.sh [--reveal] [--print-url] [directory]'
}

dir=.
has_dir=false
reveal=false
print_url=false
while [ "$#" -gt 0 ]; do
    case "$1" in
        --help) usage; exit 0 ;;
        --reveal) reveal=true ;;
        --print-url) print_url=true ;;
        --)
            shift
            if [ "$#" -ne 1 ] || "$has_dir"; then usage >&2; exit 2; fi
            dir=$1
            break
            ;;
        -*) usage >&2; exit 2 ;;
        *)
            if "$has_dir"; then usage >&2; exit 2; fi
            dir=$1
            has_dir=true
            ;;
    esac
    shift
done
if ! dir=$(raven_dir "$dir" 2>/dev/null); then
    printf '%s\n' 'Use an existing directory with a single-line path.' >&2
    exit 2
fi
if ! raven_watchable_dir "$dir"; then
    printf '%s\n' 'Choose a local folder below the filesystem root and outside the home folder itself.' >&2
    exit 2
fi
status=$(raven_status_main --cached "$dir")
case "$status" in
    'status=watched '*|'status=inside '*)
        if ! "$reveal"; then
            printf '%s\n' "${status#*"$raven_nl"}"
            exit 0
        fi
        ;;
esac

encoded=$(printf '%s' "$dir" | LC_ALL=C od -A n -v -t u1 | LC_ALL=C awk '
    {
        for (i = 1; i <= NF; i++) {
            byte = $i + 0
            char = sprintf("%c", byte)
            if (char ~ /^[A-Za-z0-9._~-]$/) printf "%s", char
            else printf "%%%02X", byte
        }
    }
')
[ -n "$encoded" ] || exit 2
url="contextraven://watch?path=$encoded"
if "$print_url"; then
    printf '%s\n' "$url"
    exit 0
fi
handoff() {
    case "$(uname -s)" in
        Darwin) open "$url" ;;
        *) xdg-open "$url" ;;
    esac
}
if ! handoff; then
    raven_app_marker remove || :
    exit 1
fi
printf '%s\n' 'Context Raven will ask before adding a new eligible folder.'
