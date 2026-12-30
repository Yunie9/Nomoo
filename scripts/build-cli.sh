#!/bin/sh
# Called by the shared Xcode scheme and the standalone development packager.
set -eu
cd "$(dirname "$0")/.."
case "${1:-}" in
    Debug) configuration=debug ;;
    Release) configuration=release ;;
    *) echo 'Usage: sh scripts/build-cli.sh Debug|Release' >&2; exit 2 ;;
esac
unset SWIFT_DEBUG_INFORMATION_FORMAT SWIFT_DEBUG_INFORMATION_VERSION
# SwiftPM's bin directory can be a symlink outside the Xcode script sandbox.
# Publish a concrete input only if the pre-action built the current sources.
input=".build/xcode-cli/$1/nomoo"
mkdir -p "$(dirname "$input")"
trap 'rm -f "$input"' EXIT
trap 'exit 1' HUP INT TERM
swift build --package-path CLI --scratch-path .build/cli --cache-path .build/swiftpm/cache \
    --config-path .build/swiftpm/config --security-path .build/swiftpm/security \
    --force-resolved-versions --product nomoo -c "$configuration"
binary=".build/cli/$configuration/nomoo"
if ! cmp -s "$binary" "$input"; then install -m 0755 "$binary" "$input"; fi
trap - EXIT
