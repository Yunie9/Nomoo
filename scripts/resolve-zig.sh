#!/bin/sh
# Print just the absolute executable path so the caller can change directories.
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
. "$root/scripts/ghostty-version.sh"

zig=${NOMOO_ZIG:-zig}
local_zig="$root/.build/tools/zig-aarch64-macos-$zig_version/zig"
if [ -z "${NOMOO_ZIG:-}" ] && [ "$(uname -m)" = arm64 ] && [ -x "$local_zig" ]; then
    zig=$local_zig
fi
zig=$(command -v "$zig") || {
    printf 'Set NOMOO_ZIG to a Zig %s executable or add it to PATH.\n' "$zig_version" >&2
    exit 1
}
case "$zig" in
    /*) ;;
    *) zig="$PWD/$zig" ;;
esac
if ! version=$("$zig" version) || [ "$version" != "$zig_version" ]; then
    printf 'Expected Zig %s for Ghostty %s. Check %s.\n' "$zig_version" "$ghostty_version" "$zig" >&2
    exit 1
fi
printf '%s\n' "$zig"
