#!/bin/sh
# CONTEXT_RAVEN_MIRROR overrides the mirror location for tests only.

raven_nl='
'
raven_app='Context Raven'
raven_download='https://www.contextraven.com/download'

raven_app_marker() (
    marker="${XDG_CONFIG_HOME:-$HOME/.config}/context-raven-agent/app-installed"
    case "$1" in
        present) [ -f "$marker" ] ;;
        write) (umask 077; mkdir -p "${marker%/*}" && touch "$marker") 2>/dev/null ;;
        remove) rm -f "$marker" 2>/dev/null ;;
    esac
)

raven_dir() (
    CDPATH='' cd -P -- "$1" || exit 1
    physical=$(pwd -P && printf '.') || exit 1
    physical=${physical%"$raven_nl".}
    # The status line and the hook ledger each use one line per path.
    case "$physical" in *"$raven_nl"*) exit 1 ;; esac
    # Some shells retain a double leading slash even on local macOS paths.
    case "$physical" in //*) physical=${physical#/} ;; esac
    printf '%s\n' "$physical"
)

raven_watchable_dir() {
    home=$(raven_dir "$HOME" 2>/dev/null) || home=$HOME
    case "$1" in
        /|"$home"|/net|/net/*|/Network|/Network/*) return 1 ;;
    esac
}

raven_bundle() {
    for bundle in "${CONTEXT_RAVEN_INSTALL_DIR:-/Applications}/$raven_app.app" "$HOME/Applications/$raven_app.app"; do
        if [ -d "$bundle" ]; then
            printf '%s\n' "$bundle"
            return
        fi
    done
    return 1
}

raven_linux_handler() {
    handler=$(xdg-mime query default x-scheme-handler/contextraven 2>/dev/null) || return 1
    [ -n "$handler" ] && printf '%s\n' "$handler"
}

raven_app_installed() {
    case "$(uname -s)" in
        Darwin)
            raven_bundle >/dev/null ||
                { [ "${1-}" != --cached ] && open -Ra "$raven_app" >/dev/null 2>&1; }
            ;;
        *) raven_linux_handler >/dev/null ;;
    esac
}

raven_app_version() {
    if ! raven_app_installed; then
        printf '%s\n' 'not installed'
        return
    fi
    if [ "$(uname -s)" = Darwin ]; then
        app=$(raven_bundle) ||
            app=$(osascript -e 'POSIX path of (path to application "Context Raven")' 2>/dev/null)
        if [ -n "$app" ]; then
            version=$(defaults read "${app%/}/Contents/Info" CFBundleShortVersionString 2>/dev/null)
            if [ -n "$version" ]; then
                printf '%s\n' "$version"
                return
            fi
        fi
    fi
    printf '%s\n' 'unknown'
}

raven_mirror_path() {
    if [ -n "${CONTEXT_RAVEN_MIRROR:-}" ]; then
        printf '%s\n' "$CONTEXT_RAVEN_MIRROR"
    elif [ "$(uname -s)" = Darwin ]; then
        printf '%s\n' "$HOME/Library/Application Support/com.contextraven.desktop/watched-folders.json"
    fi
}

# Parse JSON bytes in the C locale. Only the requested schema fields affect the result.
raven_json() {
    LC_ALL=C RAVEN_JSON_MODE=$1 RAVEN_JSON_DIR=${2-} awk '
        { json = json $0 "\n" }
        function whitespace() {
            while (substr(json, pos, 1) ~ /[ \t\r\n]/) pos++
        }
        function take(token) {
            whitespace()
            if (substr(json, pos, length(token)) != token) return 0
            pos += length(token)
            return 1
        }
        function hex4(    digits, i, digit, result) {
            digits = tolower(substr(json, pos, 4))
            if (length(digits) != 4) return -1
            for (i = 1; i <= 4; i++) {
                digit = index("0123456789abcdef", substr(digits, i, 1)) - 1
                if (digit < 0) return -1
                result = result * 16 + digit
            }
            pos += 4
            return result
        }
        function utf8(n) {
            if (n < 128) return sprintf("%c", n)
            if (n < 2048) return sprintf("%c%c", 192 + int(n / 64), 128 + n % 64)
            if (n < 65536) return sprintf("%c%c%c", 224 + int(n / 4096), 128 + int(n / 64) % 64, 128 + n % 64)
            return sprintf("%c%c%c%c", 240 + int(n / 262144), 128 + int(n / 4096) % 64, 128 + int(n / 64) % 64, 128 + n % 64)
        }
        function string_value(    c, n, low, result) {
            string_has_nul = 0
            if (!take("\"")) { invalid = 1; return "" }
            while (pos <= length(json)) {
                c = substr(json, pos++, 1)
                if (c == "\"") return result
                if (c ~ /[[:cntrl:]]/ && c != "\177") break
                if (c != "\\") { result = result c; continue }
                c = substr(json, pos++, 1)
                if (c == "u") {
                    n = hex4()
                    if (n >= 55296 && n <= 56319) {
                        if (substr(json, pos, 2) != "\\u") break
                        pos += 2
                        low = hex4()
                        if (low < 56320 || low > 57343) break
                        n = 65536 + (n - 55296) * 1024 + low - 56320
                    } else if (n < 0 || (n >= 56320 && n <= 57343)) break
                    if (n == 0) string_has_nul = 1
                    result = result utf8(n)
                } else if (c == "\"" || c == "\\" || c == "/") result = result c
                else if (c == "b") result = result "\b"
                else if (c == "f") result = result "\f"
                else if (c == "n") result = result "\n"
                else if (c == "r") result = result "\r"
                else if (c == "t") result = result "\t"
                else break
            }
            invalid = 1
            return ""
        }
        function consider(root,    prefix) {
            if (substr(root, 1, 1) != "/") { invalid = 1; return }
            if (root == dir) { state = "watched"; matched = root; return }
            prefix = root "/"
            if (state != "watched" && index(dir, prefix) == 1 && length(root) > length(matched)) {
                state = "inside"
                matched = root
            }
        }
        function object_value(scope, depth,    key, child, has_path) {
            if (take("}")) return scope != "folder"
            do {
                key = string_value()
                if (invalid || !take(":")) return 0
                child = ""
                if (scope == "mirror" && (key == "version" || key == "folders")) child = key
                if (scope == "feedback" && (key == "success" || key == "message")) child = key
                if (scope == "folder" && key == "path") { child = key; has_path = 1 }
                if (scope == "installer-manifest" && key == "platforms") child = "platforms"
                if (scope == "platforms" && key == dir) child = "artifact"
                if (scope == "artifact" && key ~ /^(url|sha256|size|version)$/) child = "artifact-" key
                if (child != "" && mode == "installer-manifest" && seen[child]++) return 0
                if (!value(child, depth + 1)) return 0
                if (take("}")) return scope != "folder" || has_path
            } while (take(","))
            return 0
        }
        function array_value(scope, depth,    child) {
            if (take("]")) return 1
            child = scope == "folders" ? "folder" : ""
            do {
                if (!value(child, depth + 1)) return 0
                if (take("]")) return 1
            } while (take(","))
            return 0
        }
        function value(scope, depth,    c, number, s) {
            if (depth > 32) return 0
            whitespace()
            c = substr(json, pos, 1)
            if (scope == "mirror" || scope == "folder" || scope == "feedback")
                return take("{") && object_value(scope, depth)
            if (scope == "installer-manifest" || scope == "platforms" || scope == "artifact")
                return take("{") && object_value(scope, depth)
            if (scope ~ /^artifact-/ && scope != "artifact-size") {
                s = string_value()
                if (invalid || string_has_nul || s ~ /[[:space:][:cntrl:]]/) return 0
                if (scope == "artifact-url" && s == "") return 0
                if (scope == "artifact-sha256" && (length(s) != 64 || s !~ /^[[:xdigit:]]+$/)) return 0
                if (scope == "artifact-version" && s !~ /^[0-9]+\.[0-9]+\.[0-9]+([-+][A-Za-z0-9.+-]+)?$/) return 0
                manifest[scope] = s
                return 1
            }
            if (scope == "artifact-size") {
                if (!match(substr(json, pos), /^[1-9][0-9]*/)) return 0
                manifest[scope] = substr(json, pos, RLENGTH)
                pos += RLENGTH
                return 1
            }
            if (scope == "folders") {
                if (!take("[") || !array_value(scope, depth)) return 0
                has_folders = 1
                return 1
            }
            if (scope == "path" || scope == "message" || c == "\"") {
                s = string_value()
                if (scope == "path") {
                    if (string_has_nul) return 0
                    consider(s)
                }
                if (scope == "message") message = s
                return !invalid && scope != "version" && scope != "success"
            }
            if (scope == "success") {
                if (take("true")) { success = 1; return 1 }
                return take("false")
            }
            if (scope != "version") {
                if (take("{")) return object_value("", depth)
                if (take("[")) return array_value("", depth)
                if (take("true") || take("false") || take("null")) return 1
            }
            if (!match(substr(json, pos), /^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/)) return 0
            number = substr(json, pos, RLENGTH)
            pos += RLENGTH
            if (scope == "version") has_version = number == "1"
            return 1
        }
        END {
            pos = 1
            dir = ENVIRON["RAVEN_JSON_DIR"]
            mode = ENVIRON["RAVEN_JSON_MODE"]
            state = "not-watched"
            if (!value(mode, 0) || invalid) exit 1
            whitespace()
            if (pos <= length(json)) exit 1
            if (mode == "mirror") {
                if (!has_version || !has_folders) exit 1
                printf "status=%s root=%s\n", state, matched
            } else if (mode == "installer-manifest") {
                if (!("artifact-url" in manifest) || !("artifact-sha256" in manifest) ||
                    !("artifact-size" in manifest) || !("artifact-version" in manifest)) exit 1
                printf "%s %s %s %s\n", manifest["artifact-url"], tolower(manifest["artifact-sha256"]),
                    manifest["artifact-size"], manifest["artifact-version"]
            } else {
                if (message != "") print message
                else if (success) print "Feedback sent."
                if (!success) exit 1
            }
        }
    '
}

raven_status_main() {
    cached=false
    case "${1-}" in
        --help) printf '%s\n' 'Usage: status.sh [--cached] [directory]'; return 0 ;;
        --cached) cached=true; shift ;;
    esac
    if [ "$#" -gt 1 ] || ! dir=$(raven_dir "${1-.}" 2>/dev/null); then
        printf '%s\n' 'status=unknown root=' 'Use an existing directory with a single-line path.'
        return 2
    fi
    lookup=
    if "$cached" && raven_app_marker present; then lookup=--cached; fi
    if ! raven_app_installed "$lookup"; then
        raven_app_marker remove || :
        printf '%s\n' 'status=app-missing root=' "Context Raven was not found. Download it at $raven_download"
        return
    fi
    if [ -z "$lookup" ]; then
        raven_app_marker write || :
    fi
    mirror=$(raven_mirror_path)
    if [ -f "$mirror" ] && status=$(raven_json mirror "$dir" < "$mirror" 2>/dev/null); then
        printf '%s\n' "$status"
        case "$status" in
            'status=watched '*) printf '%s\n' 'This folder is watched.' ;;
            'status=inside '*) printf 'This folder is inside the watched folder %s.\n' "${status#* root=}" ;;
            *) printf '%s\n' 'This folder is not watched.' ;;
        esac
    else
        printf '%s\n' 'status=unknown root=' 'Start Context Raven to make the watched-folders list available.'
    fi
}

# The other desktop commands source these helpers without running status.
case ${0##*/} in status.sh) raven_status_main "$@" ;; esac
