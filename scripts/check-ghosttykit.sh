#!/bin/sh
# The standard engine has one native slice. Local experiments and the pinned
# comparison build can also use a universal slice or an extracted archive.
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd -P)
fail() { printf 'GhosttyKit: %s\n' "$1" >&2; exit 1; }
arch=$(uname -m)

# Keep cache identity and validation together. Do not trust a restored folder
# until both the toolchain and the inputs used by Xcode match the manifest.
cache_key() (
    cd "$root"
    [ "$arch" = arm64 ] || fail 'CI requires Apple Silicon.'
    xcode=$(xcodebuild -version) || exit 1
    sdk=$(xcrun --sdk macosx --show-sdk-build-version) || exit 1
    [ -n "$xcode" ] && [ -n "$sdk" ] || fail 'Missing Xcode or SDK version.'
    scripts=$(shasum -a 256 scripts/ghostty-version.sh scripts/build-upstream-ghosttykit.sh \
        scripts/check-ghosttykit.sh scripts/resolve-zig.sh scripts/ci-toolchain.sh) || exit 1
    digest=$(printf '%s\n' "$xcode" "$sdk" "$scripts" | shasum -a 256)
    printf 'ghostty-macos-%s-%s\n' "$arch" "${digest%% *}"
)

mode=local
case "${1:-}" in
    --ci-key) cache_key; exit 0 ;;
    --native|--ci-cache|--ci-record) mode=$1; shift ;;
esac
[ "$#" = 1 ] && [ -d "$1" ] || fail 'Provide a GhosttyKit.xcframework directory.'
kit=$(CDPATH= cd -- "$1" && pwd -P)
case "$mode" in
    --ci-cache|--ci-record)
        cache="$root/.build/ci-kit"
        [ "${GITHUB_ACTIONS:-}" = true ] && [ "$kit" = "$cache/GhosttyKit.xcframework" ] ||
            fail 'Only the development workflow may use this cache.'
        unexpected=$(find "$kit" ! -type d ! -type f -print -quit)
        [ -z "$unexpected" ] && [ ! -L "$cache/manifest" ] || fail 'Unexpected file type in cache.'
        ;;
esac
set -- "$kit"/macos-*/*.a
[ "$#" = 1 ] && [ -f "$1" ] || fail "Expected a single macOS archive in $kit."
archive=$1
slice=${archive%/*}
for file in "$archive" "$slice/Headers/ghostty.h" "$slice/Headers/module.modulemap"; do
    [ -f "$file" ] && [ -s "$file" ] || fail "Missing or empty $file."
done
# Apple's cctools lipo consumes every argument after -verify_arch as an architecture.
lipo "$archive" -verify_arch "$arch" >&2 || fail "Archive does not support $arch."

if [ "$mode" != local ]; then
    [ "$archive" = "$kit/macos-$arch/libghostty-internal.a" ] ||
        fail "Missing macos-$arch/libghostty-internal.a."
    [ -f "$kit/Info.plist" ] &&
        [ "$(plutil -extract AvailableLibraries.0.LibraryIdentifier raw "$kit/Info.plist")" = "macos-$arch" ] &&
        [ "$(plutil -extract AvailableLibraries.0.LibraryPath raw "$kit/Info.plist")" = "libghostty-internal.a" ] &&
        [ "$(plutil -extract AvailableLibraries.0.HeadersPath raw "$kit/Info.plist")" = Headers ] ||
        fail 'Unexpected native framework metadata.'
fi

if [ "$mode" = --ci-cache ] || [ "$mode" = --ci-record ]; then
    key=$(cache_key)
    cd "$kit"
    hashes=$(shasum -a 256 Info.plist "macos-$arch/libghostty-internal.a" \
        "macos-$arch/Headers/ghostty.h" "macos-$arch/Headers/module.modulemap")
    if [ "$mode" = --ci-record ]; then
        printf '%s\n' "$key" "$hashes" > "$cache/manifest"
    else
        [ -f "$cache/manifest" ] && printf '%s\n' "$key" "$hashes" | cmp - "$cache/manifest" >&2 ||
            fail 'Stale or damaged CI cache.'
    fi
fi
printf '%s\n' "$archive"
