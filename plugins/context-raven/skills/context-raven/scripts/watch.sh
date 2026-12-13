#!/bin/sh

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
# shellcheck source=status.sh
. "$script_dir/status.sh"
[ "${CONTEXT_RAVEN_AUTO_WATCH_HOOK:-}" = 1 ] || raven_write_seen "$script_dir" >/dev/null 2>&1 || :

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
# The cached lookup would wrongly report the app missing outside the standard folders and skip the request.
status=$(raven_status_main "$dir")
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
    if "$reveal"; then url="$url&reveal=1"; fi
    printf '%s\n' "$url"
    exit 0
fi

write_request() (
    mirror=$(raven_mirror_path)
    [ -n "$mirror" ] || exit 1
    data_dir=$(dirname -- "$mirror") || exit 1
    requests="$data_dir/watch-requests"
    if [ -r /proc/sys/kernel/random/uuid ]; then
        IFS= read -r uuid < /proc/sys/kernel/random/uuid || exit 1
    else
        uuid=$(uuidgen) || exit 1
        uuid=$(printf '%s' "$uuid" | LC_ALL=C tr 'A-F' 'a-f') || exit 1
    fi
    seconds=$(date +%s) || exit 1
    case "$seconds" in ''|*[!0-9]*) exit 1 ;; esac

    umask 077
    mkdir -p -- "$requests" || exit 1
    file="$requests/$uuid.json"
    [ ! -e "$file" ] && [ ! -L "$file" ] || exit 1
    tmp=$(mktemp "$requests/.request.XXXXXXXX") || exit 1
    trap 'rm -f -- "$tmp"' 0
    trap 'exit 1' 1 2 15
    LC_ALL=C RAVEN_REQUEST_PATH=$dir awk -v createdAt="${seconds}000" '
        BEGIN {
            path = ENVIRON["RAVEN_REQUEST_PATH"]
            for (i = 1; i < 32; i++) control[sprintf("%c", i)] = sprintf("\\u%04x", i)
            printf "{\"path\":\""
            for (i = 1; i <= length(path); i++) {
                char = substr(path, i, 1)
                if (char == "\"" || char == "\\") printf "\\%s", char
                else if (char in control) printf "%s", control[char]
                else printf "%s", char
            }
            printf "\",\"createdAt\":%s}\n", createdAt
        }
    ' > "$tmp" && mv -f -- "$tmp" "$file" || exit 1
    printf '%s\n' "$file"
)

request_file=
case "$status" in
    'status=app-missing '*|'status=watched '*|'status=inside '*) ;;
    *)
        if request_file=$(write_request 2>/dev/null); then
            request=${request_file##*/}
            url="$url&request=${request%.json}"
        fi
        ;;
esac
if "$reveal"; then url="$url&reveal=1"; fi
handoff() {
    case "$(uname -s)" in
        # Background only when the app will add the folder without asking (a request was written) and
        # nobody asked to see it; a link that ends in the app's consent dialog must come forward.
        Darwin) if [ -n "$request_file" ] && ! "$reveal"; then open -g "$url"; else open "$url"; fi ;;
        *) xdg-open "$url" ;;
    esac
}
if ! handoff; then
    if [ -n "$request_file" ]; then rm -f -- "$request_file" 2>/dev/null || :; fi
    raven_app_marker remove || :
    exit 1
fi
printf '%s\n' 'Sent the folder to Context Raven.'
