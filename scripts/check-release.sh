#!/bin/sh
# Local preflight only. No build, submission, changes to Keychain or network.
set -eu
cd "$(dirname "$0")/.."
case "${1:-}" in
    --check-dev) mode=Development ;;
    --check-release|'') mode=Release ;;
    *) exit 2 ;;
esac
failed=0
missing() { printf '%s blocked: %s\n' "$mode" "$1" >&2; failed=1; }
for tool in git swift swiftc python3 lipo iconutil codesign ditto shasum; do
    command -v "$tool" >/dev/null || missing "$tool unavailable"
done
if xcodebuild -version && xcrun --sdk macosx --show-sdk-version; then
    swiftc --version | grep -E 'Swift version ([6-9]|[0-9]{2,})\.' || missing 'use Swift 6 or newer'
    xcrun --sdk macosx metal --version >/dev/null 2>&1 &&
        xcrun --sdk macosx --find metallib >/dev/null 2>&1 ||
        missing 'install Metal Toolchain in Xcode Settings > Components'
else
    missing 'select full Xcode with DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer'
fi
if zig=$(sh scripts/resolve-zig.sh); then
    printf 'Zig: %s\n' "$zig"
else
    missing 'Zig unavailable or incompatible'
fi
if [ "$mode" = Development ]; then
    if [ "$failed" = 0 ]; then echo 'PASS standard development preflight'; fi
    exit "$failed"
fi

[ -n "${NOMOO_PROJECT_URL:-}" ] || missing 'set NOMOO_PROJECT_URL to the published GitHub repository'
case "${NOMOO_RELEASE_SIGNING:-adhoc}" in
    adhoc) ;;
    developer-id)
        case "${NOMOO_SIGN_IDENTITY:-}" in
            "Developer ID Application: "*)
                set -- find-identity -v -p codesigning
                if [ -n "${NOMOO_SIGN_KEYCHAIN:-}" ]; then set -- "$@" "$NOMOO_SIGN_KEYCHAIN"; fi
                security "$@" | grep -Fq "\"$NOMOO_SIGN_IDENTITY\"" ||
                    missing 'Developer ID Application identity unavailable'
                ;;
            *) missing 'set NOMOO_SIGN_IDENTITY to the full Developer ID Application identity' ;;
        esac
        [ -n "${NOMOO_NOTARY_PROFILE:-}" ] || missing 'set NOMOO_NOTARY_PROFILE to a notarytool keychain profile'
        for tool in notarytool stapler; do
            xcrun --find "$tool" >/dev/null 2>&1 || missing "Xcode $tool unavailable"
        done
        ;;
    *) missing 'expected adhoc or developer-id signing' ;;
esac
if [ ! -e .git ] || ! git rev-parse --verify -q HEAD >/dev/null; then
    missing 'a source commit is required'
elif ! changes=$(git status --porcelain --untracked-files=all); then
    missing 'cannot inspect the source checkout'
elif [ -n "$changes" ]; then
    missing 'build from a clean release checkout'
fi
if [ "$failed" = 0 ]; then echo 'PASS local release preflight'; fi
exit "$failed"
