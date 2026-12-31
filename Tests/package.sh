#!/bin/sh
# Exercise failure paths on disposable copies of a verified development build.
set -eu
cd "$(dirname "$0")/.."
latest=.build/releases/Nomoo-latest-dev
link=$(readlink "$latest")
set -- "$latest"/*.zip
test "$#" = 1 && test -f "$1" || { echo 'Build a development package first.' >&2; exit 1; }
zip=${1##*/}
work=$(mktemp -d "$PWD/.build/package test.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
cp "$1" "$1.sha256" "$latest/BuildInfo.txt" "$work/"
ditto -x -k "$work/$zip" "$work"
resources="$work/Nomoo.app/Contents/Resources"
channel=$(plutil -extract NomooBuildChannel raw "$work/Nomoo.app/Contents/Info.plist")
test "$channel" != release

reject() {
    error=$1
    shift
    if "$@" > "$work/log" 2>&1 || ! grep -Fq "$error" "$work/log"; then
        cat "$work/log" >&2
        echo "Expected rejection: $error" >&2
        exit 1
    fi
}

python3 -I scripts/verify-package.py "$work/$zip"
helper="$work/Nomoo.app/Contents/Helpers/nomoo"
"$helper" --help > /dev/null
test "$(readlink "$helper-dev")" = nomoo
test "$("$helper-dev" --version)" = "$("$helper" --version)"
test "$("$helper" --version)" = "$(plutil -extract CFBundleShortVersionString raw Sources/Info.plist)"
printf 'bad digest\n' > "$work/$zip.sha256"
reject 'ZIP checksum' python3 -I scripts/verify-package.py "$work/$zip"
cp "$latest/$zip.sha256" "$work/"
printf 'wrong.manifest=1\n' >> "$work/BuildInfo.txt"
reject 'BuildInfo.txt differs' python3 -I scripts/verify-package.py "$work/$zip"

set -- python3 -I scripts/verify-package.py --assembled "$work/Nomoo.app" "$channel"
"$@"
printf '\n' >> "$resources/m0.ghostty"
reject 'm0.ghostty differs' "$@"
cp "$latest/Nomoo.app/Contents/Resources/m0.ghostty" "$resources/"
printf 'nomoo.channel=release\n' >> "$resources/BuildInfo.txt"
reject 'duplicate nomoo.channel' "$@"
reject 'Invalid NOMOO_PROJECT_URL' env NOMOO_PROJECT_URL='https://github.com/example/repo
another-line' sh scripts/package.sh --check-dev
reject 'Invalid NOMOO_GHOSTTY_SOURCE_COMMIT' env NOMOO_GHOSTTYKIT="$work" \
    NOMOO_GHOSTTY_SOURCE_COMMIT=bad sh scripts/package.sh --upstream-candidate
test "$(readlink "$latest")" = "$link"
echo 'PASS package contents, invalid manifests, checksums and development launcher'
