#!/bin/sh

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || script_dir=
if [ -n "$script_dir" ]; then
    # shellcheck source=status.sh
    . "$script_dir/status.sh"
    raven_write_seen "$script_dir" >/dev/null 2>&1 || :
fi

readonly bundle_id='com.contextraven.desktop'
readonly team_id='6KQHA9L45G'
signing_requirement="anchor apple generic and identifier \"$bundle_id\" and certificate leaf[subject.OU] = \"$team_id\""
signing_requirement="$signing_requirement and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

if [ "$#" -eq 1 ] && [ "$1" = --help ]; then
    printf '%s\n' 'Usage: install.sh --yes (after explicit consent)'
    exit 0
fi

refuse() {
    printf 'result=refused reason=%s\n' "$1"
    exit 1
}

[ "$#" -eq 1 ] && [ "$1" = --yes ] || refuse consent
[ -n "$script_dir" ] || refuse setup

kernel=${CONTEXT_RAVEN_UNAME_S:-$(uname -s)}
machine=${CONTEXT_RAVEN_UNAME_M:-$(uname -m)}
case "$kernel:$machine" in
    Darwin:arm64|Darwin:aarch64) ;;
    *)
        printf 'result=unsupported\nNo Context Raven desktop installer is available for this platform.\n%s\n' "$raven_download"
        exit 1
        ;;
esac

download_root='https://downloads.contextraven.com/desktop/'
allowed_url() {
    case "$1" in
        "$download_root"*)
            path=${1#"$download_root"}
            case "/$path/" in
                //|*[!a-zA-Z0-9._/-]*|*/../*|*/./*) return 1 ;;
            esac
            ;;
        file:///*) [ "${CONTEXT_RAVEN_TEST:-}" = 1 ] ;;
        *) return 1 ;;
    esac
}

fetch() {
    # Disable curl configuration, URL globbing and redirects.
    protocol='=https'
    case "$1" in file:///*) protocol='=file' ;; esac
    code=$(curl -q --fail --silent --globoff --proto "$protocol" \
        --connect-timeout 10 --max-time 120 --max-filesize "$3" \
        --output "$2" --write-out '%{http_code}' -- "$1") || return 1
    case "$1:$code" in https://*:200|file://*:000) return 0 ;; esac
    return 1
}

manifest_url=${CONTEXT_RAVEN_MANIFEST_URL:-"${download_root}downloads.json"}
allowed_url "$manifest_url" || refuse host
install_dir=${CONTEXT_RAVEN_INSTALL_DIR:-/Applications}
if [ ! -d "$install_dir" ] || [ ! -w "$install_dir" ]; then
    install_dir="$HOME/Applications"
    [ -d "$install_dir" ] || mkdir -p "$install_dir" 2>/dev/null || refuse permission
fi
[ -d "$install_dir" ] && [ -w "$install_dir" ] || refuse permission
install_dir=$(raven_dir "$install_dir" 2>/dev/null) || refuse install-dir
target="$install_dir/$raven_app.app"

work=$(mktemp -d "${TMPDIR:-/tmp}/context-raven-install.XXXXXXXX") || refuse setup
mount="$work/mount"
attached=false
staging=
promotion_started=false
installed=false

detach() {
    hdiutil detach "$mount" >/dev/null 2>&1 || hdiutil detach -force "$mount" >/dev/null 2>&1
}

bundle_identity() {
    stat -f '%d:%i' "$1" 2>/dev/null
}

cleanup() {
    if "$attached" && detach; then attached=false; fi
    if [ -n "$staging" ]; then
        if ! "$installed"; then
            if "$promotion_started" && [ ! -e "$staging/$raven_app.app" ]; then
                # Move only our staged bundle back. A competing directory can own the target.
                moved="$target"
                if [ ! -L "$target" ] && [ -d "$target/$raven_app.app" ]; then
                    moved="$target/$raven_app.app"
                fi
                if [ "$(bundle_identity "$moved")" = "$copied_identity" ] &&
                    mv -h "$moved" "$copied" 2>/dev/null; then
                    rm -rf "$copied"
                fi
            fi
            if [ -d "$staging/previous.app" ] &&
                { [ -e "$target" ] || [ -L "$target" ] || ! mv -h "$staging/previous.app" "$target"; }; then
                printf 'Previous app remains at %s/previous.app\n' "$staging" >&2
                staging=
            fi
        fi
        if [ -n "$staging" ]; then rm -rf "$staging"; fi
    fi
    if "$attached"; then
        printf 'Could not detach the image at %s\n' "$mount" >&2
    else
        rm -rf "$work"
    fi
}
trap cleanup 0
trap 'refuse interrupted' 1 2 15

fetch "$manifest_url" "$work/downloads.json" 65536 || refuse download
artifact=$(raven_json installer-manifest darwin-aarch64 < "$work/downloads.json" 2>/dev/null) || refuse manifest
IFS=' ' read -r url expected_sha expected_size version <<EOF
$artifact
EOF
allowed_url "$url" || refuse host
fetch "$url" "$work/installer.dmg" "$expected_size" || refuse download
actual_size=$(wc -c < "$work/installer.dmg" | awk '{ print $1 }')
[ "$actual_size" = "$expected_size" ] || refuse size
actual_sha=$(shasum -a 256 "$work/installer.dmg") || refuse checksum
[ "${actual_sha%% *}" = "$expected_sha" ] || refuse checksum

mkdir "$mount" || refuse mount
# Install the cleanup before attach can mount the image or receive a signal.
attached=true
if ! hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$work/installer.dmg" >/dev/null 2>&1; then
    if detach || [ -z "$(ls -A "$mount")" ]; then attached=false; fi
    refuse mount
fi
[ -d "$mount/$raven_app.app" ] && [ ! -L "$mount/$raven_app.app" ] || refuse bundle

# Reserve the staging name and serialize promotion in this directory.
stage_path="$install_dir/.context-raven-install"
if ! mkdir -m 700 "$stage_path" 2>/dev/null; then
    printf 'result=refused reason=staging\n'
    if [ -d "$stage_path" ]; then
        printf 'Another installation is active or was interrupted. Staging directory: %s\n' "$stage_path"
        if [ -d "$stage_path/previous.app" ]; then
            printf 'After checking that the other installer has stopped, recover the previous app from %s/previous.app.\n' "$stage_path"
        else
            printf 'If no installer is running: Remove the folder %s and try again.\n' "$stage_path"
        fi
    fi
    exit 1
fi
staging="$stage_path"
copied="$staging/$raven_app.app"
ditto "$mount/$raven_app.app" "$copied" >/dev/null 2>&1 || refuse copy
if ! codesign --verify --deep --strict "-R=$signing_requirement" "$copied" >/dev/null 2>&1 ||
    ! spctl --assess --type execute "$copied" >/dev/null 2>&1; then
    refuse signature
fi
detach || refuse detach
attached=false

copied_identity=$(bundle_identity "$copied") || refuse replace
if [ -e "$target" ] || [ -L "$target" ]; then
    [ -d "$target" ] && [ ! -L "$target" ] || refuse install-dir
    mv -h "$target" "$staging/previous.app" 2>/dev/null || refuse replace
fi
promotion_started=true
mv -h "$copied" "$target" 2>/dev/null || refuse replace
[ -d "$target/Contents" ] && [ ! -e "$target/$raven_app.app" ] || refuse replace
installed=true
raven_app_marker write || :
if open -a "$target" >/dev/null 2>&1; then
    printf 'result=installed version=%s path=%s\n' "$version" "$target"
else
    printf 'result=installed version=%s launched=false path=%s\n' "$version" "$target"
fi
