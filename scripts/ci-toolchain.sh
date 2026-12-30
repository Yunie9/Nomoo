#!/bin/sh
# Explicit preparation on ephemeral Apple Silicon runners. Local builds never
# download an Xcode component or change the selected developer directory.
set -eu
cd "$(dirname "$0")/.."
. ./scripts/ghostty-version.sh
[ "$(uname -m)" = arm64 ] || { echo 'An Apple Silicon macOS runner is required.' >&2; exit 1; }
xcodebuild -version
if ! xcrun -sdk macosx metal --version >/dev/null 2>&1 || ! xcrun -sdk macosx --find metallib >/dev/null 2>&1; then
    [ "${GITHUB_ACTIONS:-}" = true ] || { echo 'Install Metal Toolchain in Xcode first.' >&2; exit 1; }
    xcodebuild -downloadComponent metalToolchain
fi
xcrun -sdk macosx metal --version
xcrun -sdk macosx --find metallib

name="zig-aarch64-macos-$zig_version"
folder="$PWD/.build/tools"
mkdir -p "$folder"
temporary=$(mktemp -d "$folder/ci.XXXXXX")
install_dir=
cleanup() {
    rm -rf "$temporary"
    if [ -n "$install_dir" ]; then rm -rf "$install_dir"; fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
curl -q --fail --location --show-error --silent --retry 3 --connect-timeout 30 \
    --proto '=https' --proto-redir '=https' \
    -o "$temporary/$name.tar.xz" "https://ziglang.org/download/$zig_version/$name.tar.xz"
(cd "$temporary" && printf '%s  %s\n' "$zig_macos_arm64_sha256" "$name.tar.xz" | shasum -a 256 -c -)
tar -xf "$temporary/$name.tar.xz" -C "$temporary"
# Only populate a CI-specific tools directory. Keep local toolchains untouched.
install_dir=$(mktemp -d "$folder/verified.XXXXXX")
mv "$temporary/$name" "$install_dir/"
zig=$(NOMOO_ZIG="$install_dir/$name/zig" sh scripts/resolve-zig.sh)
if [ -n "${GITHUB_ENV:-}" ]; then
    printf 'NOMOO_ZIG=%s\n' "$zig" >> "$GITHUB_ENV"
else
    printf 'NOMOO_ZIG=%s\n' "$zig"
fi
install_dir=
