#!/bin/sh
set -eu

scripts=$1
work=$2/install
mkdir -p "$work/bin" "$work/target/Context Raven.app"
export XDG_CONFIG_HOME="$work/config"
export CONTEXT_RAVEN_INSTALL_DIR="$work/target"
export CONTEXT_RAVEN_MANIFEST_URL="file://$work/downloads.json"
export CONTEXT_RAVEN_UNAME_S=Darwin CONTEXT_RAVEN_UNAME_M=arm64 CONTEXT_RAVEN_TEST=1
export RAVEN_INSTALL_LOG="$work/operations"
export RAVEN_INSTALL_IMAGE="$work/image.dmg"
export RAVEN_INSTALL_APPS="$work/image"
RAVEN_REAL_CURL=$(command -v curl)
RAVEN_REAL_HDIUTIL=$(command -v hdiutil || :)
RAVEN_REAL_CODESIGN=$(command -v codesign || :)
RAVEN_REAL_DITTO=$(command -v ditto || :)
RAVEN_REAL_MV=$(command -v mv)
RAVEN_TEST_OS=$(command -p uname -s)
export RAVEN_REAL_CURL RAVEN_REAL_HDIUTIL RAVEN_REAL_CODESIGN RAVEN_REAL_DITTO RAVEN_REAL_MV
export RAVEN_TEST_OS
export RAVEN_INSTALL_MANIFEST="$work/downloads.json"
export TMPDIR="$work"
marker="$XDG_CONFIG_HOME/context-raven-agent/app-installed"
target="$CONTEXT_RAVEN_INSTALL_DIR/Context Raven.app"
staged="$CONTEXT_RAVEN_INSTALL_DIR/.context-raven-install/Context Raven.app"
mkdir -p "$RAVEN_INSTALL_APPS/Context Raven.app/Contents"
printf 'previous app bytes\n' > "$target/old"
printf 'new app bytes\n' > "$RAVEN_INSTALL_APPS/Context Raven.app/Contents/fixture"
printf 'image fixture\n' > "$RAVEN_INSTALL_IMAGE"

cat > "$work/bin/curl" <<'STUB'
#!/bin/sh
for url do :; done
printf 'download %s\n' "$url" >> "$RAVEN_INSTALL_LOG"
printf '%s\n' "$@" >> "$RAVEN_INSTALL_LOG.curl"
case "$url" in
    file:///*) exec "$RAVEN_REAL_CURL" "$@" ;;
    https://downloads.contextraven.com/desktop/downloads.json|https://downloads.contextraven.com/desktop/installer.dmg)
        case "$url" in
            */downloads.json) fixture=$RAVEN_INSTALL_MANIFEST ;;
            *) fixture=$RAVEN_INSTALL_IMAGE ;;
        esac
        for arg do
            if [ "${previous:-}" = --output ]; then cp "$fixture" "$arg" || exit 99; fi
            previous=$arg
        done
        printf '200'
        ;;
    *) exit 99 ;;
esac
STUB
cat > "$work/bin/hdiutil" <<'STUB'
#!/bin/sh
case "$1" in
    attach) mount=$5; action=attach ;;
    detach) for mount do :; done; action=detach ;;
esac
if [ "${RAVEN_INSTALL_NATIVE:-}" = 1 ]; then
    "$RAVEN_REAL_HDIUTIL" "$@" || exit "$?"
else
    case "$action" in
        attach)
            [ "$2" = -readonly ] && [ "$3" = -nobrowse ] && [ "$4" = -mountpoint ] || exit 98
            cp -R "$RAVEN_INSTALL_APPS/Context Raven.app" "$mount/" || exit 98
            : > "$RAVEN_INSTALL_LOG.mounted"
            ;;
        detach)
            [ -f "$RAVEN_INSTALL_LOG.mounted" ] || exit 98
            rm "$RAVEN_INSTALL_LOG.mounted"
            ;;
    esac
fi
printf '%s %s\n' "$action" "$mount" >> "$RAVEN_INSTALL_LOG"
STUB
cat > "$work/bin/ditto" <<'STUB'
#!/bin/sh
printf 'copy %s\n' "$2" >> "$RAVEN_INSTALL_LOG"
if [ -n "$RAVEN_REAL_DITTO" ]; then exec "$RAVEN_REAL_DITTO" "$@"; fi
cp -R "$1" "$2"
STUB
cat > "$work/bin/codesign" <<'STUB'
#!/bin/sh
printf 'codesign %s\n' "$*" >> "$RAVEN_INSTALL_LOG"
if [ "${RAVEN_INSTALL_NATIVE:-}" = 1 ] ||
   { [ "${RAVEN_INSTALL_FAIL:-}" = codesign ] && [ -n "$RAVEN_REAL_CODESIGN" ]; }; then
    exec "$RAVEN_REAL_CODESIGN" "$@"
fi
requirement=
app=$4
if [ "$#" -eq 5 ]; then
    requirement=${4#-R=}
    app=$5
fi
[ -f "$app/Contents/fixture" ] || exit 98
case "${RAVEN_INSTALL_FAIL:-}" in
    codesign) exit 3 ;;
    wrong-team)
        case "$requirement" in *' and certificate leaf[subject.OU] = "6KQHA9L45G"'*) exit 3 ;; esac
        ;;
    wrong-identifier)
        case "$requirement" in *' and identifier "com.contextraven.desktop"'*) exit 3 ;; esac
        ;;
    wrong-intermediate)
        case "$requirement" in *' and certificate 1[field.1.2.840.113635.100.6.2.6] exists'*) exit 3 ;; esac
        ;;
    wrong-leaf)
        case "$requirement" in *' and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'*) exit 3 ;; esac
        ;;
esac
STUB
cat > "$work/bin/spctl" <<'STUB'
#!/bin/sh
printf 'spctl %s\n' "$*" >> "$RAVEN_INSTALL_LOG"
[ -f "$4/Contents/fixture" ] && [ "${RAVEN_INSTALL_FAIL:-}" != spctl ]
STUB
cat > "$work/bin/open" <<'STUB'
#!/bin/sh
printf 'launch %s\n' "$*" >> "$RAVEN_INSTALL_LOG"
[ -f "$2/Contents/fixture" ] && [ "${RAVEN_INSTALL_FAIL:-}" != launch ]
STUB
cat > "$work/bin/mv" <<'STUB'
#!/bin/sh
[ "$1" = -h ] || exit 98
shift
case "$1" in
    */.context-raven-install/'Context Raven.app')
        case "${RAVEN_INSTALL_FAIL:-}" in
            nested)
                mkdir -p "$2/Contents" || exit 98
                printf '%s\n' 'competing app bytes' > "$2/Contents/competing"
                exec "$RAVEN_REAL_MV" "$@"
                ;;
            missing-contents)
                "$RAVEN_REAL_MV" "$1/Contents" "$1/Invalid" || exit 98
                ;;
        esac
        ;;
esac
if [ "$RAVEN_TEST_OS" = Darwin ]; then exec "$RAVEN_REAL_MV" -h "$@"; fi
exec "$RAVEN_REAL_MV" -T "$@"
STUB
if [ "$RAVEN_TEST_OS" != Darwin ]; then
    RAVEN_REAL_STAT=$(command -v stat)
    export RAVEN_REAL_STAT
    cat > "$work/bin/stat" <<'STUB'
#!/bin/sh
[ "$1" = -f ] && [ "$2" = '%d:%i' ] || exit 98
exec "$RAVEN_REAL_STAT" -c "$2" "$3"
STUB
fi
chmod +x "$work/bin/"*
export PATH="$work/bin:$PATH"

fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
equal() { [ "$2" = "$3" ] || fail "$1 expected <$2>, got <$3>"; }
snapshot() {
    # List each direct entry separately so the scratch parent's metadata cannot pad the columns.
    LC_ALL=C find "$CONTEXT_RAVEN_INSTALL_DIR" ! -path "$CONTEXT_RAVEN_INSTALL_DIR" -prune -exec ls -ld {} \; |
        LC_ALL=C sort
    find "$CONTEXT_RAVEN_INSTALL_DIR" -type f -exec shasum -a 256 {} \; | LC_ALL=C sort
}
manifest() {
    python3 - "$work/downloads.json" "$@" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

out, path, scenario = sys.argv[1:]
artifact = Path(path)
data = artifact.read_bytes()
record = {"file": artifact.name, "version": "0.1.13", "url": artifact.as_uri(),
          "size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
if scenario == "checksum":
    record["sha256"] = "0" * 64
if scenario == "size":
    record["size"] += 1
if scenario == "oversized":
    record["size"] -= 1
if scenario == "https":
    record["url"] = "https://downloads.contextraven.com/desktop/installer.dmg"
if scenario == "lookalike":
    record["url"] = "https://downloads.contextraven.com.evil/desktop/installer.dmg"
if scenario == "embedded":
    record["url"] = "https://evil.invalid/?https://downloads.contextraven.com/desktop/installer.dmg"
if scenario == "traversal":
    record["url"] = "https://downloads.contextraven.com/desktop/../installer.dmg"
if scenario == "missing":
    del record["version"]
if scenario == "wrong-type":
    record["size"] = str(record["size"])
if scenario == "duplicate":
    record["other"] = "duplicate"
document = json.dumps({"version": "0.1.13", "platforms": {"windows-x86_64": record,
                       "darwin-aarch64": record}}, indent=2)
if scenario == "duplicate":
    document = document.replace('"other": "duplicate"', '"version": "0.1.14"')
Path(out).write_text(document, encoding="utf-8")
PY
}
run() {
    : > "$RAVEN_INSTALL_LOG"
    : > "$RAVEN_INSTALL_LOG.curl"
    code=0
    output=$("$@" 2>"$work/diagnostics") || code=$?
    first_line=$(printf '%s\n' "$output" | sed -n '1p')
}
without_test_flag() (
    unset CONTEXT_RAVEN_TEST
    exec "$@"
)
before=$(snapshot)
before_directory=$(LC_ALL=C ls -ld "$CONTEXT_RAVEN_INSTALL_DIR")
refused() {
    equal "$1" "$2" "$first_line"
    equal "$1-exit" 1 "$code"
    equal "$1-target" "$before" "$(snapshot)"
    [ ! -e "$marker" ] || fail "$1 wrote a marker"
}
no_install_operation() {
    equal "$1-directory" "$before_directory" "$(LC_ALL=C ls -ld "$CONTEXT_RAVEN_INSTALL_DIR")"
    if grep -Eq '^(attach|copy|codesign|spctl|launch) ' "$RAVEN_INSTALL_LOG"; then
        fail "$1 did an install operation"
    fi
}

run "$scripts/install.sh"
refused install-consent 'result=refused reason=consent'
equal install-consent-no-download '' "$(cat "$RAVEN_INSTALL_LOG")"

for scenario in checksum size lookalike embedded traversal missing wrong-type duplicate; do
    manifest "$RAVEN_INSTALL_IMAGE" "$scenario"
    run "$scripts/install.sh" --yes
    case "$scenario" in
        lookalike|embedded|traversal) reason=host ;;
        missing|wrong-type|duplicate) reason=manifest ;;
        *) reason="$scenario" ;;
    esac
    refused "install-$scenario" "result=refused reason=$reason"
    no_install_operation "install-$scenario"
    case "$reason" in
        host|manifest)
            equal "install-$scenario-downloads" "download $CONTEXT_RAVEN_MANIFEST_URL" "$(cat "$RAVEN_INSTALL_LOG")"
            ;;
    esac
done

manifest "$RAVEN_INSTALL_IMAGE" valid
# This is valid JSON even with the extra bytes. The cap must stop it before parsing.
awk 'BEGIN { printf "%65536s", "" }' >> "$work/downloads.json"
run "$scripts/install.sh" --yes
refused install-manifest-limit 'result=refused reason=download'
equal install-manifest-limit-downloads "download $CONTEXT_RAVEN_MANIFEST_URL" "$(cat "$RAVEN_INSTALL_LOG")"

manifest "$RAVEN_INSTALL_IMAGE" oversized
run "$scripts/install.sh" --yes
refused install-artifact-limit 'result=refused reason=download'
no_install_operation install-artifact-limit

manifest "$RAVEN_INSTALL_IMAGE" valid
run without_test_flag "$scripts/install.sh" --yes
refused install-local-manifest 'result=refused reason=host'
equal install-local-manifest-no-download '' "$(cat "$RAVEN_INSTALL_LOG")"
trusted_manifest=https://downloads.contextraven.com/desktop/downloads.json
run without_test_flag env CONTEXT_RAVEN_MANIFEST_URL="$trusted_manifest" "$scripts/install.sh" --yes
refused install-local-artifact 'result=refused reason=host'
equal install-local-artifact-downloads "download $trusted_manifest" "$(cat "$RAVEN_INSTALL_LOG")"
for platform in Darwin:x86_64 Linux:aarch64; do
    run env CONTEXT_RAVEN_UNAME_S="${platform%:*}" CONTEXT_RAVEN_UNAME_M="${platform#*:}" "$scripts/install.sh" --yes
    refused "install-unsupported-${platform%:*}" 'result=unsupported'
    equal "install-unsupported-$platform-download" 'https://www.contextraven.com/download' \
        "$(printf '%s\n' "$output" | tail -n 1)"
    equal "install-unsupported-$platform-no-download" '' "$(cat "$RAVEN_INSTALL_LOG")"
done

for check in codesign spctl wrong-team wrong-identifier wrong-intermediate wrong-leaf; do
    run env RAVEN_INSTALL_FAIL="$check" "$scripts/install.sh" --yes
    refused "install-$check-refused" 'result=refused reason=signature'
    mounted=$(sed -n 's/^attach //p' "$RAVEN_INSTALL_LOG")
    [ -n "$mounted" ] || fail "install-$check-mount was not reached"
    equal "install-$check-detach" "$mounted" "$(sed -n 's/^detach //p' "$RAVEN_INSTALL_LOG")"
    [ ! -e "$RAVEN_INSTALL_LOG.mounted" ] || fail "install-$check-detach left the fixture mounted"
    case "$(sed -n '/^codesign /p' "$RAVEN_INSTALL_LOG")" in
        "codesign --verify --deep --strict "*"$staged") ;;
        *) fail install-codesign-staged ;;
    esac
    case "$check" in
        spctl)
            grep -Fxq "spctl --assess --type execute $staged" \
                "$RAVEN_INSTALL_LOG" || fail install-spctl-staged
            ;;
        wrong-*)
            if grep -Eq '^(spctl|launch) ' "$RAVEN_INSTALL_LOG"; then
                fail "install-$check-refused proceeded after the identity check"
            fi
            ;;
    esac
done

run env RAVEN_INSTALL_FAIL=nested "$scripts/install.sh" --yes
stage="$CONTEXT_RAVEN_INSTALL_DIR/.context-raven-install"
equal install-nested-refused 'result=refused reason=replace' "$first_line"
equal install-nested-exit 1 "$code"
equal install-nested-preserved 'competing app bytes' "$(cat "$target/Contents/competing")"
[ ! -e "$target/Context Raven.app" ] || fail install-nested-cleaned
equal install-nested-recovery "Previous app remains at $stage/previous.app" "$(cat "$work/diagnostics")"
equal install-nested-backup 'previous app bytes' "$(cat "$stage/previous.app/old")"
[ ! -e "$marker" ] || fail install-nested-marker
if grep -q '^launch ' "$RAVEN_INSTALL_LOG"; then fail install-nested-launched; fi
rm "$target/Contents/competing"
rmdir "$target/Contents" "$target"
"$RAVEN_REAL_MV" "$stage/previous.app" "$target"
rmdir "$stage"

run env RAVEN_INSTALL_FAIL=missing-contents "$scripts/install.sh" --yes
refused install-missing-contents-refused 'result=refused reason=replace'
if grep -q '^launch ' "$RAVEN_INSTALL_LOG"; then fail install-missing-contents-launched; fi

if [ -n "$RAVEN_REAL_HDIUTIL" ] && [ -n "$RAVEN_REAL_CODESIGN" ]; then
    parent=${work%/install}
    if "$RAVEN_REAL_HDIUTIL" create -verbose -volname "CR-${parent##*.}" -srcfolder "$RAVEN_INSTALL_APPS" \
            -format UDRO "$work/native.dmg" >"$work/create.log" 2>&1; then
        manifest "$work/native.dmg" valid
        run env RAVEN_INSTALL_NATIVE=1 "$scripts/install.sh" --yes
        refused install-native-unsigned 'result=refused reason=signature'
        mounted=$(sed -n 's/^attach //p' "$RAVEN_INSTALL_LOG")
        [ -n "$mounted" ] || fail 'install-native-unsigned never mounted the image'
        equal install-native-detach "$mounted" "$(sed -n 's/^detach //p' "$RAVEN_INSTALL_LOG")"
        "$RAVEN_REAL_HDIUTIL" info -plist > "$work/images.plist"
        python3 - "$work/images.plist" "$mounted" <<'PY'
import os
import plistlib
import sys

with open(sys.argv[1], "rb") as stream:
    images = plistlib.load(stream)["images"]
for image in images:
    for entity in image.get("system-entities", []):
        if os.path.realpath(entity.get("mount-point", "/")) == os.path.realpath(sys.argv[2]):
            raise SystemExit("FAIL install-native-detach image remains mounted")
PY
        printf '%s\n' 'PASS native DMG detach after unsigned bundle refusal'
    elif grep -Fq 'Cannot start hdiejectd because app is sandboxed' "$work/create.log"; then
        printf '%s\n' 'SKIP native DMG (sandbox blocks hdiejectd)'
    else
        cat "$work/create.log" >&2
        fail 'install-native-unsigned could not create the DMG'
    fi
else
    printf '%s\n' 'SKIP native DMG (requires macOS)'
fi

manifest "$RAVEN_INSTALL_IMAGE" valid
mkdir "$stage"
"$RAVEN_REAL_MV" "$target" "$stage/previous.app"
run "$scripts/install.sh" --yes
equal install-abandoned-staging 'result=refused reason=staging' "$first_line"
equal install-abandoned-exit 1 "$code"
case "$output" in
    *"$stage/previous.app"*) ;;
    *) fail install-abandoned-recovery-path ;;
esac
equal install-abandoned-backup 'previous app bytes' "$(cat "$stage/previous.app/old")"
"$RAVEN_REAL_MV" "$stage/previous.app" "$target"
rmdir "$stage"

mkdir "$stage"
printf '%s\n' 'interrupted staging bytes' > "$stage/partial"
run "$scripts/install.sh" --yes
equal install-abandoned-no-backup 'result=refused reason=staging' "$first_line"
equal install-abandoned-no-backup-exit 1 "$code"
case "$output" in
    *"Remove the folder $stage and try again."*) ;;
    *) fail install-abandoned-remove-instructions ;;
esac
equal install-abandoned-preserved 'interrupted staging bytes' "$(cat "$stage/partial")"
rm "$stage/partial"
rmdir "$stage"

run env RAVEN_INSTALL_FAIL=launch "$scripts/install.sh" --yes
equal install-launch-failed-result "result=installed version=0.1.13 launched=false path=$target" "$first_line"
equal install-launch-failed-exit 0 "$code"
equal install-launch-failed-new-app 'new app bytes' "$(cat "$target/Contents/fixture")"
[ ! -e "$target/old" ] && [ ! -e "$stage" ] || fail install-launch-failed-kept-app
[ -f "$marker" ] || fail install-launch-failed-marker
rm "$marker"

manifest "$RAVEN_INSTALL_IMAGE" https
run env CONTEXT_RAVEN_MANIFEST_URL="$trusted_manifest" "$scripts/install.sh" --yes
equal install-success "result=installed version=0.1.13 path=$target" "$first_line"
equal install-success-exit 0 "$code"
expected_requirement='anchor apple generic and identifier "com.contextraven.desktop" and certificate leaf[subject.OU] = "6KQHA9L45G"'
expected_requirement="$expected_requirement and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
expected_requirement="$expected_requirement and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
grep -Fxq "codesign --verify --deep --strict -R=$expected_requirement $staged" \
    "$RAVEN_INSTALL_LOG" || fail install-signing-requirement
expected_options() {
    printf '%s\n' -q --fail --silent --globoff --proto '=https' --connect-timeout 10 --max-time 120 \
        --max-filesize "$1" --output '<destination>' --write-out '%{http_code}' -- "$2"
}
equal install-download-options "$(expected_options 65536 "$trusted_manifest"
    expected_options "$(wc -c < "$RAVEN_INSTALL_IMAGE" | awk '{ print $1 }')" \
        'https://downloads.contextraven.com/desktop/installer.dmg')" \
    "$(awk 'previous == "--output" { print "<destination>"; previous = ""; next }
        { print; previous = $0 }' "$RAVEN_INSTALL_LOG.curl")"
[ -f "$marker" ] || fail install-marker-write
[ ! -e "$target/old" ] || fail 'install-success left the previous app in place'
equal install-new-bytes 'new app bytes' "$(cat "$target/Contents/fixture")"
equal install-launch "launch -a $target" "$(tail -n 1 "$RAVEN_INSTALL_LOG")"

mkdir "$work/first-install"
manifest "$RAVEN_INSTALL_IMAGE" valid
run env CONTEXT_RAVEN_INSTALL_DIR="$work/first-install" XDG_CONFIG_HOME="$work/first-config" "$scripts/install.sh" --yes
equal install-first-run "result=installed version=0.1.13 path=$work/first-install/Context Raven.app" "$first_line"
equal install-first-run-exit 0 "$code"
equal install-first-run-app 'new app bytes' "$(cat "$work/first-install/Context Raven.app/Contents/fixture")"
[ -f "$work/first-config/context-raven-agent/app-installed" ] || fail install-first-run-marker

mkdir "$work/read-only" "$work/fallback-home"
chmod a-w "$work/read-only"
if [ -w "$work/read-only" ]; then
    # Root can write a mode 0555 directory. Use a blocked path for its fallback test.
    rmdir "$work/read-only"
    : > "$work/read-only"
fi
fallback_target="$work/fallback-home/Applications/Context Raven.app"
run env HOME="$work/fallback-home" CONTEXT_RAVEN_INSTALL_DIR="$work/read-only" \
    XDG_CONFIG_HOME="$work/fallback-config" "$scripts/install.sh" --yes
equal install-permission-fallback "result=installed version=0.1.13 path=$fallback_target" "$first_line"
equal install-permission-fallback-exit 0 "$code"
equal install-permission-fallback-app 'new app bytes' "$(cat "$fallback_target/Contents/fixture")"
mkdir "$work/blocked-home"
: > "$work/blocked-home/Applications"
run env HOME="$work/blocked-home" CONTEXT_RAVEN_INSTALL_DIR="$work/read-only" "$scripts/install.sh" --yes
equal install-permission-refusal 'result=refused reason=permission' "$first_line"
equal install-permission-refusal-exit 1 "$code"
equal install-permission-before-download '' "$(cat "$RAVEN_INSTALL_LOG")"
printf '%s\n' 'PASS macOS installer fixtures (local files, staged copy, rollback and marker)'
