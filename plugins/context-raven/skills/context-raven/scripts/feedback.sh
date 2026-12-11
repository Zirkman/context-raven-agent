#!/bin/sh

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P) || exit 2
# shellcheck source=status.sh
. "$script_dir/status.sh"
raven_write_seen "$script_dir" >/dev/null 2>&1 || :

usage() {
    printf '%s\n' 'Usage: feedback.sh --message <text> --email <address> [--image <file>]… [--yes]'
}

invalid() {
    printf '%s\n' "$1" >&2
    exit 2
}

endpoint='https://api.contextraven.com/api/feedback'
message=
email=
images=
image_count=0
total_bytes=0
confirmed=false
remaining=$#
# Keep the original arguments at the front and append curl form arguments at the end.
while [ "$remaining" -gt 0 ]; do
    option=$1
    shift
    remaining=$((remaining - 1))
    case "$option" in
        --help) usage; exit 0 ;;
        --yes) confirmed=true; continue ;;
        --message|--email|--image|--endpoint)
            [ "$remaining" -gt 0 ] || invalid "Missing value for $option."
            value=$1
            shift
            remaining=$((remaining - 1))
            ;;
        *) usage >&2; exit 2 ;;
    esac
    case "$option" in
        --message) message=$value ;;
        --email) email=$value ;;
        --endpoint) endpoint=$value ;; # Test-only override.
        --image)
            case "$value" in /*) file=$value ;; *) file=$PWD/$value ;; esac
            case "$file" in *"$raven_nl"*) invalid 'Use an image with a single-line path.' ;; esac
            [ -f "$file" ] && [ -r "$file" ] || invalid "Image is not readable: $file"
            case "$file" in
                *.[Pp][Nn][Gg]) mime=image/png ;;
                *.[Jj][Pp][Gg]|*.[Jj][Pp][Ee][Gg]) mime=image/jpeg ;;
                *.[Ww][Ee][Bb][Pp]) mime=image/webp ;;
                *.[Gg][Ii][Ff]) mime=image/gif ;;
                *) invalid "Use a PNG, JPEG, WebP or GIF image: $file" ;;
            esac
            bytes=$(wc -c < "$file") || invalid "Could not read the image size: $file"
            image_count=$((image_count + 1))
            total_bytes=$((total_bytes + bytes))
            [ "$image_count" -le 10 ] && [ "$total_bytes" -le 10485760 ] ||
                invalid 'Use at most 10 images and 10 MB in total.'
            images="${images}${raven_nl}$file ($mime)"
            # curl form syntax needs its own quoting for commas, semicolons and quotes.
            curl_path=$(printf '%s' "$file" | sed 's/[\\"]/\\&/g')
            set -- "$@" --form "images=@\"$curl_path\";type=$mime"
            ;;
    esac
done

# Count UTF-8 code points independently of the caller locale.
length=$(printf '%s' "$message" | LC_ALL=C tr -d '\200-\277' | wc -c)
[ "$length" -ge 1 ] && [ "$length" -le 4000 ] || invalid 'Use a message of 1 to 4000 characters.'
[ -n "$email" ] || invalid 'Supply your reply-to email address.'
version=$(raven_app_version)
platform=$(uname -sr)
client=$(raven_seen_client "$script_dir")
plugin_version=$(raven_plugin_version "$script_dir" "$client" 2>/dev/null) || plugin_version=unknown
plugin="$plugin_version · $client"

if ! "$confirmed"; then
    printf 'Message:\n%s\nEmail: %s\nVersion: %s\nPlatform: %s\nPlugin: %s\nImages: %s\n' \
        "$message" "$email" "$version" "$platform" "$plugin" "${images:-none}"
    exit 3
fi

if ! response=$(curl -q --silent --show-error --connect-timeout 10 --max-time 60 --retry 0 \
    --noproxy 'localhost,127.0.0.1,::1' \
    --write-out '\n%{http_code}' \
    --form-string "message=$message" --form-string "email=$email" \
    --form-string "version=$version" --form-string "platform=$platform" \
    --form-string "plugin=$plugin" \
    "$@" --url "$endpoint"); then
    printf 'HTTP %s\n%s\n' "${response##*"$raven_nl"}" 'Could not complete the feedback request.' >&2
    exit 1
fi
http_status=${response##*"$raven_nl"}
body=${response%"$raven_nl"*}
printf 'HTTP %s\n' "$http_status"
server_success=false
if server_message=$(printf '%s\n' "$body" | raven_json feedback); then
    server_success=true
fi
if [ -n "$server_message" ]; then
    printf '%s\n' "$server_message"
fi
case "$http_status" in
    200) "$server_success" ;;
    429|503) printf '%s\n' 'Please try again later.'; exit 1 ;;
    *) exit 1 ;;
esac
