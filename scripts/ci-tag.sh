#!/bin/sh
# Output only the verified commit. Never execute a release from an arbitrary ref.
set -eu
cd "$(dirname "$0")/.."
export LC_ALL=C
[ "$#" -eq 1 ] || { echo 'Usage: sh scripts/ci-tag.sh TAG' >&2; exit 2; }
tag=${1:?Provide the existing release tag}
case "$tag" in
    *[!a-z0-9.-]*) echo 'Invalid tag characters.' >&2; exit 1 ;;
esac
if ! printf '%s\n' "$tag" | grep -Exq 'v[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[1-9][0-9]*)?'; then
    echo 'Expected vX.Y.Z or vX.Y.Z-(alpha|beta|rc).N' >&2
    exit 1
fi
commit=$(git rev-parse --verify "refs/tags/$tag^{commit}")
git merge-base --is-ancestor "$commit" "${NOMOO_MAIN_REF:-HEAD}" || { echo 'Tag is outside the selected main history.' >&2; exit 1; }
version=$(git show "$commit:Sources/Info.plist" | python3 -I -c 'import plistlib, sys; print(plistlib.loads(sys.stdin.buffer.read())["CFBundleShortVersionString"])')
test "${tag%%-*}" = "v$version" || { echo 'Tag and application version differ.' >&2; exit 1; }
printf '%s\n' "$commit"
