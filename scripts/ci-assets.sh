#!/bin/sh
# Collect the finalized package for this CI run. Never scan sibling releases.
set -eu
cd "$(dirname "$0")/.."
: "${RUNNER_TEMP:?}" "${GITHUB_OUTPUT:?}"
version=$(plutil -extract CFBundleShortVersionString raw Sources/Info.plist)
build=$(plutil -extract CFBundleVersion raw Sources/Info.plist)
arch=$(uname -m)
commit=$(git rev-parse --verify HEAD)
releases="$PWD/.build/releases"
fail() { echo "CI assets: $*" >&2; exit 1; }
[ "$#" -eq 1 ] || fail 'expected dev or release'
case "$1" in
    dev)
        channel=upstream-xcode
        bundle=dev.nomoo.preview
        name="Nomoo-$version-$channel-$arch"
        directory=$(readlink "$releases/Nomoo-latest-dev")
        ;;
    release)
        channel=release
        bundle=dev.nomoo.app
        name="Nomoo-$version-$build-$arch"
        # Finalization removes the leading dot from this run's unique stage.
        : "${NOMOO_RELEASE_STAGE:?}"
        stage=${NOMOO_RELEASE_STAGE##*/}
        directory=${stage#.}
        test "$NOMOO_RELEASE_STAGE" = "$releases/.$directory"
        test ! -e "$NOMOO_RELEASE_STAGE"
        ;;
    *) fail 'expected dev or release' ;;
esac
case "$directory" in
    */*|*[!A-Za-z0-9._-]*) fail 'invalid output directory' ;;
    "$name."??????) ;;
    *) fail "expected a finalized $name package" ;;
esac
test ! -L "$releases/$directory"
cd "$releases/$directory"
archive="$name.zip"
set -- *.zip
[ "$#" -eq 1 ] && [ "$1" = "$archive" ] || fail "expected exactly $archive"
for file in "$archive" "$archive.sha256" BuildInfo.txt; do
    [ -f "$file" ] && [ ! -L "$file" ] || fail "missing or linked $file"
done

assets=$(mktemp -d "$RUNNER_TEMP/nomoo-assets.XXXXXX")
trap 'rm -rf "$assets"' EXIT
trap 'exit 1' HUP INT TERM
cp "$archive" "$archive.sha256" "$assets/"
unzip -p "$assets/$archive" Nomoo.app/Contents/Resources/BuildInfo.txt > "$assets/BuildInfo.txt"
cmp BuildInfo.txt "$assets/BuildInfo.txt"
cd "$assets"
checksum=$(shasum -a 256 "$archive")
printf '%s\n' "$checksum" | cmp - "$archive.sha256"
set --
if [ "$channel" = release ]; then
    set -- "signing=${NOMOO_RELEASE_SIGNING:-adhoc}"
fi
for field in "$@" "version=$version" "build=$build" "architecture=$arch" "source.head=$commit" \
             "channel=$channel" "bundle_id=$bundle"; do
    # A duplicate field is ambiguous even if one of the entries matches.
    actual=$(awk -F= -v key="nomoo.${field%%=*}" '$1 == key {print}' BuildInfo.txt)
    [ "$actual" = "nomoo.$field" ] || fail "manifest mismatch for $field"
done
test ! -e "$RUNNER_TEMP/artifacts" && test ! -L "$RUNNER_TEMP/artifacts" || fail 'artifact directory exists'
mv "$assets" "$RUNNER_TEMP/artifacts"
trap - EXIT
printf 'archive=%s\ndigest=%s\n' "$archive" "${checksum%% *}" >> "$GITHUB_OUTPUT"
