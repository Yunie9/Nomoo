#!/bin/sh
# Finalize an assembled bundle. No build or dependency download runs here.
set -eu
cd "$(dirname "$0")/.."
stage=${1:?Missing staging directory}
channel=${2:?Missing channel}
test "$(dirname "$stage")" = "$PWD/.build/releases"
test ! -L "$stage" && test ! -L "$stage/Nomoo.app" || exit 1
app="$stage/Nomoo.app"
resources="$app/Contents/Resources"
cli="$app/Contents/Helpers/nomoo"
manifest="$resources/BuildInfo.txt"
version=$(plutil -extract CFBundleShortVersionString raw Sources/Info.plist)
build=$(plutil -extract CFBundleVersion raw Sources/Info.plist)
arch=$(uname -m)
release=false
notarize=false
release_name="Nomoo-$version-$channel-$arch"
if [ "$channel" = release ]; then
    release=true
    case "${NOMOO_RELEASE_SIGNING:-adhoc}" in
        adhoc) ;;
        developer-id) notarize=true ;;
        *) exit 2 ;;
    esac
    grep -Fxq "nomoo.signing=${NOMOO_RELEASE_SIGNING:-adhoc}" "$manifest"
    release_name="Nomoo-$version-$build-$arch"
    test -e .git
    changes=$(git status --porcelain --untracked-files=all)
    test -z "$changes"
    commit=$(git rev-parse --verify HEAD)
    grep -Fxq "nomoo.source.head=$commit" "$manifest"
fi
case "${stage##*/}" in
    ".$release_name."??????) ;;
    *) echo 'Unexpected staging directory' >&2; exit 1 ;;
esac

# Reject missing runtime resources and inconsistent provenance before signing.
python3 -I scripts/verify-package.py --assembled "$app" "$channel"
sign_binary() {
    if "$notarize"; then
        if [ -n "${NOMOO_SIGN_KEYCHAIN:-}" ]; then set -- --keychain "$NOMOO_SIGN_KEYCHAIN" "$1"; fi
        codesign --force --options runtime --timestamp --sign "$NOMOO_SIGN_IDENTITY" "$@"
    else
        codesign --force --sign - "$1"
    fi
}
sign_binary "$cli"
sign_binary "$app"
codesign --verify --deep --strict "$app"
"$cli" --help > /dev/null
test "$("$cli" --version)" = "$version"
if "$notarize"; then
    ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/submission.zip"
    set -- --keychain-profile "$NOMOO_NOTARY_PROFILE" --wait --output-format json
    if [ -n "${NOMOO_NOTARY_KEYCHAIN:-}" ]; then set -- "$@" --keychain "$NOMOO_NOTARY_KEYCHAIN"; fi
    result=0
    xcrun notarytool submit "$stage/submission.zip" "$@" > "$stage/notary.json" || result=$?
    status=$(plutil -extract status raw "$stage/notary.json" 2>/dev/null || true)
    if [ "$result" != 0 ] || [ "$status" != Accepted ]; then
        submission=$(plutil -extract id raw "$stage/notary.json" 2>/dev/null || true)
        printf 'Notarization failed (exit %s, status %s, submission %s).\n' \
            "$result" "${status:-unknown}" "${submission:-unavailable}" >&2
        exit 1
    fi
    rm "$stage/submission.zip"
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
fi
cp "$resources/BuildInfo.txt" "$stage/BuildInfo.txt"

zip="$release_name.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$zip"
(
    cd "$stage"
    shasum -a 256 "$zip" > "$zip.sha256"
)
python3 -I scripts/verify-package.py "$stage/$zip"

stage_name="${stage##*/}"
output="$PWD/.build/releases/${stage_name#.}"
test ! -e "$output" && test ! -L "$output" || exit 1
mv "$stage" "$output"
if "$release"; then
    printf '%s\n' "$output/$zip"
    exit 0
fi
latest="$PWD/.build/releases/Nomoo-latest-dev"
if [ -e "$latest" ] && [ ! -L "$latest" ]; then
    printf 'Cannot update link: %s already exists. Build saved in %s\n' "$latest" "$output" >&2
    exit 1
fi
# macOS mv -h replaces the link itself, even when it points to a directory.
ln -s "${output##*/}" "$output/.latest-link"
mv -fh "$output/.latest-link" "$latest"
printf '%s\n' "$output/$zip"
