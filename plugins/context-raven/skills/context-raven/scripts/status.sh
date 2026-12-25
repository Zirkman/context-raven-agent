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

raven_git_dirs() {
    common_dir=$(git rev-parse --git-common-dir && printf '.') || return 1
    common_dir=$(raven_dir "${common_dir%"$raven_nl".}") || return 1
    git_dir=$(raven_dir "$1")
}

raven_git_root() (
    if [ "${1-}" = --main-worktree ]; then
        git_dir=$(git rev-parse --git-dir && printf '.') || exit 1
        raven_git_dirs "${git_dir%"$raven_nl".}" || exit 1
        if [ "$git_dir" != "$common_dir" ]; then
            [ "$(git --git-dir="$common_dir" rev-parse --is-bare-repository)" = false ] || exit 1
            raven_dir "$common_dir/.."
            exit
        fi
    fi
    root=$(git rev-parse --show-toplevel && printf '.') || exit 1
    raven_dir "${root%"$raven_nl".}"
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
    LC_ALL=C RAVEN_JSON_MODE=$1 RAVEN_JSON_DIR=${2-} RAVEN_JSON_AUTO_WATCH=${CONTEXT_RAVEN_AUTO_WATCH_HOOK:-} awk '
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
            if (root == dir) { state = "watched"; matched = root; return }
            prefix = root "/"
            if (state != "watched" && index(dir, prefix) == 1 && length(root) > length(matched)) {
                state = "inside"
                matched = root
            }
        }
        # A record is kept for an hour. A time in the future does not count.
        function fresh(now) {
            return !(last_seen == "" || last_seen + 0 < now - 3600000 || last_seen + 0 > now + 999)
        }
        # 1 when version a is higher than b, -1 when it is lower, 0 when both are equal numbers.
        function compare_versions(a, b,    left, right, i) {
            split(a, left, ".")
            split(b, right, ".")
            for (i = 1; i <= 3; i++) {
                if (left[i] + 0 > right[i] + 0) return 1
                if (left[i] + 0 < right[i] + 0) return -1
            }
            return 0
        }
        # True when a prompt must leave the agent record as it is. It never lowers the version.
        function keep_agent(input,    part, recorded, order) {
            split(input, part, "\n")
            recorded = agent["agent-pluginVersion"]
            if (agent["agent-client"] != part[1] || recorded ~ /^[[:space:]]*$/ || length(recorded) > 128 || last_seen + 0 <= 0) return 0
            if (recorded != part[2]) {
                if (recorded !~ /^[0-9]+\.[0-9]+\.[0-9]+$/ || part[2] !~ /^[0-9]+\.[0-9]+\.[0-9]+$/) return 1
                order = compare_versions(recorded, part[2])
                if (order != 0) return order > 0
            }
            return fresh(part[3] + 0)
        }
        function object_value(scope, depth,    key, child, root, inactive) {
            if (take("}")) return scope != "folder"
            do {
                key = string_value()
                if (invalid || !take(":")) return 0
                child = ""
                if (scope == "mirror" && (key == "version" || key == "folders")) child = key
                if (scope == "open-kinds" && (key == "version" || key == "kinds")) child = key
                if (scope == "open-preferences" && !string_has_nul && (key == "version" || key == "off")) {
                    if (seen[key]++) return 0
                    child = key == "version" ? "preference-version" : key
                }
                if (scope == "kinds") {
                    if (key == "" || string_has_nul || key ~ /[[:cntrl:]]/ || kind_ids["k:" key]++) return 0
                    kinds = kinds key "\n"
                    child = "kind-extensions"
                }
                if (scope == "inactive-removed") {
                    if (string_has_nul || key != "roots" || seen[key]++) return 0
                    child = "roots"
                }
                if (scope == "feedback" && (key == "success" || key == "message")) child = key
                if (scope == "installer-manifest" && key == "platforms") child = "platforms"
                if (scope == "platforms" && key == dir) child = "artifact"
                if (scope == "artifact" && key ~ /^(url|sha256|size|version)$/) child = "artifact-" key
                if (scope == "plugin-manifest" && key == "version") child = "artifact-version"
                if (scope == "activity" && key == "lastSeen") child = "last-seen"
                if (scope == "agent" && !string_has_nul && key ~ /^(client|pluginVersion|lastSeen|projectRoot)$/) {
                    if (seen[key]++) return 0
                    child = key == "lastSeen" ? "last-seen" : "agent-" key
                }
                if (scope == "hook-input" && !string_has_nul && (key == "cwd" || key == "workspacePaths")) {
                    if (hook_seen[key]++) return 0
                    child = key == "cwd" ? "hook-cwd" : "hook-workspaces"
                }
                if (child != "" && (mode == "installer-manifest" || mode == "plugin-manifest") && seen[child]++) return 0
                if (scope == "folder" && !string_has_nul && key == "path") {
                    root = string_value()
                    if (invalid || string_has_nul || substr(root, 1, 1) != "/") return 0
                } else {
                    if (scope == "folder" && !string_has_nul && key == "inactive") {
                        whitespace()
                        inactive = substr(json, pos, 4) == "true"
                    }
                    if (!value(child, depth + 1)) return 0
                }
                if (take("}")) {
                    if (scope != "folder") return 1
                    if (root == "") return 0
                    if (!inactive || auto_watch) consider(root)
                    return 1
                }
            } while (take(","))
            return 0
        }
        function array_value(scope, depth,    child) {
            if (take("]")) return 1
            child = scope == "folders" ? "folder" : ""
            if (scope == "roots") child = "inactive-root"
            if (scope == "kind-extensions") child = "kind-extension"
            if (scope == "hook-workspaces") child = "hook-workspace"
            if (scope == "off") child = "off-id"
            do {
                if (!value(child, depth + 1)) return 0
                if (take("]")) return 1
            } while (take(","))
            return 0
        }
        function value(scope, depth,    c, number, s, start) {
            if (depth > 32) return 0
            whitespace()
            c = substr(json, pos, 1)
            if (scope == "mirror" || scope == "folder" || scope == "feedback" || scope == "inactive-removed")
                return take("{") && object_value(scope, depth)
            if (scope == "installer-manifest" || scope == "plugin-manifest" || scope == "platforms" || scope == "artifact")
                return take("{") && object_value(scope, depth)
            if (scope == "open-kinds" || scope == "kinds" || scope == "open-preferences" || scope == "hook-input")
                return take("{") && object_value(scope, depth)
            if (scope == "activity" || scope == "agent") return take("{") && object_value(scope, depth)
            if (scope == "agent-client" || scope == "agent-pluginVersion") {
                if (c != "\"") return 0
                agent[scope] = string_value()
                return !invalid && !string_has_nul
            }
            if (scope == "agent-projectRoot") {
                if (c != "\"") return take("null")
                string_value()
                return !invalid
            }
            if (scope == "last-seen") {
                if (last_seen != "" || !match(substr(json, pos), /^[0-9]+/)) return 0
                last_seen = substr(json, pos, RLENGTH)
                pos += RLENGTH
                return 1
            }
            if (scope == "hook-workspaces") return c == "[" ? take("[") && array_value(scope, depth) : value("", depth)
            if (scope == "hook-cwd" || scope == "hook-workspace") {
                if (c != "\"") return value("", depth)
                s = string_value()
                if (invalid) return 0
                # A folder to enter: absolute, one line. The first usable workspace is the fallback.
                if (!string_has_nul && substr(s, 1, 1) == "/" && index(s, "\n") == 0) {
                    if (scope == "hook-cwd") hook_cwd = s
                    else if (hook_workspace == "") hook_workspace = s
                }
                return 1
            }
            if (scope == "preference-version") {
                start = pos
                if (!value("", depth)) return 0
                has_preference_version = 1
                has_version = pos == start + 1 && c == "1"
                return 1
            }
            if (scope == "kind-extensions") return take("[") && array_value(scope, depth)
            if (scope == "off") {
                if (!take("[")) return value("", depth)
                has_off = 1
                return array_value(scope, depth)
            }
            if (scope == "off-id" && c != "\"") {
                bad_off = 1
                return value("", depth)
            }
            if (scope == "kind-extension" || scope == "off-id") {
                start = pos
                s = string_value()
                if (invalid) return 0
                if (scope == "off-id") {
                    off_id[++off_count] = string_has_nul ? "nul:" s : "k:" s
                    off_raw[off_count] = substr(json, start, pos - start)
                }
                return 1
            }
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
            if (scope == "roots") return take("[") && array_value(scope, depth)
            if (scope == "inactive-root") {
                s = string_value()
                if (invalid || string_has_nul || substr(s, 1, 1) != "/") return 0
                # The shell ledger cannot represent paths containing newlines.
                if (index(s, "\n") == 0) roots = roots s "\n"
                return 1
            }
            if (scope == "message" || c == "\"") {
                s = string_value()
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
            if (scope == "version")
                has_version = mode ~ /^open-/ ? number + 0 == 1 : number == "1"
            return 1
        }
        function print_open_preferences(    i, n, ids, key, state, separator) {
            state = ENVIRON["RAVEN_OPEN_STATE"]
            n = split(ENVIRON["RAVEN_OPEN_KINDS"], ids, "\n")
            for (i = 1; i <= off_count; i++) disabled[off_id[i]] = 1
            if (state == "") {
                for (i = 1; i <= n; i++) print ids[i], disabled["k:" ids[i]] ? "off" : "on"
                return
            }
            key = "k:" dir
            printf "{\"version\":1,\"off\":["
            for (i = 1; i <= off_count; i++) {
                if (state == "on" && off_id[i] == key) continue
                printf "%s%s", separator, off_raw[i]
                separator = ","
            }
            if (state == "off" && !disabled[key]) {
                printf "%s\"", separator
                for (i = 1; i <= length(dir); i++) {
                    key = substr(dir, i, 1)
                    if (key == "\"" || key == "\\") printf "\\"
                    printf "%s", key
                }
                printf "\""
            }
            print "]}"
        }
        END {
            pos = 1
            dir = ENVIRON["RAVEN_JSON_DIR"]
            mode = ENVIRON["RAVEN_JSON_MODE"]
            auto_watch = ENVIRON["RAVEN_JSON_AUTO_WATCH"] == "1"
            state = "not-watched"
            if (mode == "inactive-removed") {
                # The reader appends a completion marker so awk can count bytes even without a final newline.
                bytes = length(json) - 2
                if (bytes < 0 || bytes > 65536 || substr(json, bytes + 1, 1) != ".") exit 1
                json = substr(json, 1, bytes)
            }
            if (!value(mode, 0) || invalid) exit 1
            whitespace()
            if (pos <= length(json)) exit 1
            if (mode == "mirror") {
                if (!has_version || !has_folders) exit 1
                printf "status=%s root=%s\n", state, matched
            } else if (mode == "open-kinds") {
                if (!has_version || kinds == "") exit 1
                printf "%s", kinds
            } else if (mode == "open-preferences") {
                # Readers share the writer schema; parser quirks outside it can differ.
                if (has_preference_version && !has_version) exit 3
                if (!has_version || !has_off || bad_off) exit 1
                print_open_preferences()
            } else if (mode == "activity") {
                # Shell time is rounded down to seconds. Accept milliseconds in this second.
                if (!fresh(ENVIRON["RAVEN_JSON_DIR"] + 0)) exit 1
            } else if (mode == "agent") {
                if (!keep_agent(ENVIRON["RAVEN_JSON_DIR"])) exit 1
            } else if (mode == "hook-input") {
                if (hook_cwd == "") hook_cwd = hook_workspace
                if (hook_cwd == "") exit 1
                print hook_cwd
            } else if (mode == "inactive-removed") {
                printf "%s", roots
            } else if (mode == "installer-manifest") {
                if (!("artifact-url" in manifest) || !("artifact-sha256" in manifest) ||
                    !("artifact-size" in manifest) || !("artifact-version" in manifest)) exit 1
                printf "%s %s %s %s\n", manifest["artifact-url"], tolower(manifest["artifact-sha256"]),
                    manifest["artifact-size"], manifest["artifact-version"]
            } else if (mode == "plugin-manifest") {
                if (!("artifact-version" in manifest)) exit 1
                print manifest["artifact-version"]
            } else {
                if (message != "") print message
                else if (success) print "Feedback sent."
                if (!success) exit 1
            }
        }
    '
}

# True when script folder $1 lies in the plugin cache of host folder $2, also through a link.
raven_in_plugin_cache() (
    cache=$(cd -P -- "$2/plugins/cache" 2>/dev/null && pwd -P) || exit 1
    case "$1" in "$cache"/*) exit 0 ;; esac
    exit 1
)

raven_seen_client() {
    # Codex plugin hooks set PLUGIN_ROOT and CLAUDE_PLUGIN_ROOT but not CODEX_THREAD_ID,
    # so the plugin's Codex hook names its client. The Antigravity hook does the same, because
    # Antigravity also loads plugins from folders other than ~/.gemini.
    if [ "${CONTEXT_RAVEN_SEEN_CLIENT:-}" = codex ]; then
        printf '%s\n' codex
    elif [ "${CONTEXT_RAVEN_SEEN_CLIENT:-}" = antigravity ]; then
        printf '%s\n' antigravity
    # PLUGIN_ROOT is shared by non-Claude plugin hosts. The hook uses the same veto.
    elif [ -n "${CLAUDE_PLUGIN_ROOT:-}" ] && [ -z "${PLUGIN_ROOT:-}" ]; then
        printf '%s\n' claude-code
    else
        # A host shell also passes its variables to scripts in an ordinary checkout.
        # Only the installed copy counts: a marketplace clone lies beside the cache.
        if [ -n "${CODEX_THREAD_ID:-}" ] && raven_in_plugin_cache "$1" "${CODEX_HOME:-$HOME/.codex}"; then
            printf '%s\n' codex; return
        fi
        case "$1:${PLUGIN_ROOT:-}" in
            */.gemini/config/plugins/*|*/.gemini/antigravity-ide/plugins/*) printf '%s\n' antigravity; return ;;
        esac
        if [ -n "${CLAUDECODE:-}" ] && [ -z "${PLUGIN_ROOT:-}" ] &&
            raven_in_plugin_cache "$1" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; then
            printf '%s\n' claude-code; return
        fi
        printf '%s\n' unknown
    fi
}

raven_write_seen_file() (
    umask 077
    mkdir -p -- "$1" || exit 1
    file="$1/$2.json"
    [ ! -d "$file" ] || exit 1
    tmp=$(mktemp "$1/.seen.XXXXXXXX") || exit 1
    trap 'rm -f -- "$tmp"' 0
    trap 'exit 1' 1 2 15
    printf '%s\n' "$3" > "$tmp" && mv -f -- "$tmp" "$file"
)

raven_plugin_version() (
    plugin="$1/../../.."
    case "$2" in
        codex) manifest=.codex-plugin/plugin.json; fallback=.claude-plugin/plugin.json ;;
        antigravity) manifest=.antigravity-plugin/plugin.json; fallback=plugin.json ;;
        *) manifest=.claude-plugin/plugin.json; fallback=.codex-plugin/plugin.json ;;
    esac
    [ -f "$plugin/$manifest" ] || manifest=$fallback
    [ -f "$plugin/$manifest" ] || exit 1
    raven_json plugin-manifest < "$plugin/$manifest"
)

# True when the record $1 is at most 16 KiB, the limit of the app, and raven_json keeps it.
# A larger file would also cost awk more time than a hook has.
raven_keeps_record() {
    [ -f "$1" ] && [ "$(head -c 16385 "$1" | wc -c)" -le 16384 ] && raven_json "$2" "$3" < "$1"
}

raven_write_seen() (
    # Inherited Git variables name another repository than the session's folder.
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
    mirror=$(raven_mirror_path)
    [ -n "$mirror" ] || exit 1
    data_dir=$(dirname -- "$mirror") || exit 1
    if [ "${2-}" = --prompt ]; then
        [ -d "$data_dir" ] && [ -w "$data_dir" ] || exit 0
        if [ "${3-}" = --hook-input ]; then
            project=$(head -c 65536 | raven_json hook-input) && cd -P -- "$project" || exit 0
        fi
    fi
    agents="$data_dir/agents"
    client=$(raven_seen_client "$1")
    version=$(raven_plugin_version "$1" "$client") || exit 1

    # "--no-project" names no project without asking Git, which a hook may not wait for.
    if [ "${2-}" = --no-project ]; then root=; else root=$(raven_git_root --main-worktree) || root=; fi
    seen=$(date +%s)000 || exit 1
    case "$seen" in ''|*[!0-9]*) exit 1 ;; esac

    root_json=$(LC_ALL=C RAVEN_PROJECT_ROOT=$root awk '
        BEGIN {
            root = ENVIRON["RAVEN_PROJECT_ROOT"]
            if (root == "") { print "null"; exit }
            printf "\""
            for (i = 1; i < 32; i++) control[sprintf("%c", i)] = sprintf("\\u%04x", i)
            for (i = 1; i <= length(root); i++) {
                char = substr(root, i, 1)
                if (char == "\"" || char == "\\") printf "\\%s", char
                else if (char in control) printf "%s", control[char]
                else printf "%s", char
            }
            print "\""
        }
    ') || exit 1
    result=0
    # A prompt keeps a current record. An older plugin in a running session must not lower it.
    record="$agents/$client.json"
    if [ "${2-}" != --prompt ] || ! raven_keeps_record "$record" agent "$client$raven_nl$version$raven_nl$seen"; then
        raven_write_seen_file "$agents" "$client" \
            "{\"client\":\"$client\",\"pluginVersion\":\"$version\",\"lastSeen\":$seen,\"projectRoot\":$root_json}" || result=1
    fi
    if [ -n "$root" ]; then
        checksum=$(printf '%s' "$root" | cksum) || exit 1
        id="${checksum%% *}-${checksum##* }"
        record="$data_dir/activity/$id.json"
        if [ "${2-}" != --prompt ] || ! raven_keeps_record "$record" activity "$seen"; then
            raven_write_seen_file "$data_dir/activity" "$id" \
                "{\"projectRoot\":$root_json,\"lastSeen\":$seen,\"client\":\"$client\"}" || result=1
        fi
    fi
    exit "$result"
)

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
case ${0##*/} in
    status.sh)
        script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || script_dir=
        if [ "${1-}" = --prompt ]; then
            [ -n "$script_dir" ] && raven_write_seen "$script_dir" "$@" >/dev/null 2>&1
            exit 0
        fi
        if [ -n "$script_dir" ]; then raven_write_seen "$script_dir" >/dev/null 2>&1 || :; fi
        if [ "$#" -eq 1 ] && [ "$1" = --session-start ]; then exit 0; fi
        raven_status_main "$@"
        ;;
esac
