#!/bin/sh
# Exercise the pinned build and CI cache without a network, Metal, or Zig.
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
work=$(mktemp -d "$PWD/.build/engine test.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$work/scripts" "$work/bin"
cp scripts/ghostty-version.sh scripts/build-upstream-ghosttykit.sh scripts/ci-toolchain.sh \
    scripts/check-ghosttykit.sh scripts/resolve-zig.sh "$work/scripts/"
cd "$work"
. ./scripts/ghostty-version.sh
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR GIT_CONFIG_COUNT
export GIT_CONFIG_GLOBAL="$work/gitconfig" GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
export GITHUB_ACTIONS=true GITHUB_ENV="$work/github-env" NOMOO_ZIG="$work/bin/zig"
export PATH="$work/bin:$PATH"

reject() {
    if "$@" >"$work/output" 2>&1; then
        printf 'Unexpected success: %s\n' "$*" >&2
        exit 1
    fi
}

git init -q -b main origin
git config --file "$GIT_CONFIG_GLOBAL" "url.file://$work/origin.insteadOf" https://github.com/ghostty-org/ghostty.git
git config --file "$GIT_CONFIG_GLOBAL" advice.detachedHead false
mkdir origin/include
echo 'macos/*.xcframework/' > origin/.gitignore
echo header > origin/include/ghostty.h
echo module > origin/include/module.modulemap
git -C origin add .
git -C origin -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm fixture
git -C origin tag "v$ghostty_version"

printf '#!/bin/sh\necho arm64\n' > bin/uname
printf '#!/bin/sh\necho Xcode\n' > bin/xcodebuild
printf '#!/bin/sh\necho "${SDK_FIXTURE:-sdk}"\n' > bin/xcrun
printf '#!/bin/sh\ntest -s "$1" && test "$2" = -verify_arch && test "$3" = arm64\n' > bin/lipo
cat > bin/zig <<'ZIG'
#!/bin/sh
set -eu
case "$1" in
    version) echo "$ZIG_FIXTURE"; exit 0 ;;
    build) echo 'writing test slice' ;;
    *) exit 1 ;;
esac
# The standard build must never consume the experiment's local tarball cache.
test "$ZIG_GLOBAL_CACHE_DIR" = "${PWD%/*}/zig-cache-$ZIG_FIXTURE"
kit=macos/GhosttyKit.xcframework
mkdir -p "$kit/macos-arm64/Headers"
cp include/* "$kit/macos-arm64/Headers/"
echo archive > "$kit/macos-arm64/libghostty-internal.a"
plutil -create xml1 "$kit/Info.plist"
plutil -insert AvailableLibraries -json '[{"LibraryIdentifier":"macos-arm64","LibraryPath":"libghostty-internal.a","HeadersPath":"Headers"}]' "$kit/Info.plist"
ZIG
chmod +x bin/*
export ZIG_FIXTURE=wrong
reject sh scripts/resolve-zig.sh
export ZIG_FIXTURE=$zig_version
test "$(NOMOO_ZIG=bin/zig sh scripts/resolve-zig.sh)" = "$NOMOO_ZIG"

# Never fetch a real toolchain. Only the verified fixture can reach GITHUB_ENV.
name="zig-aarch64-macos-$zig_version"
mkdir "$name"
cp bin/zig "$name/"
tar -cJf fixture.tar.xz "$name"
cat > bin/curl <<'CURL'
#!/bin/sh
set -eu
while [ "$1" != -o ]; do shift; done
cp fixture.tar.xz "$2"
CURL
chmod +x bin/curl
reject sh scripts/ci-toolchain.sh
test ! -e "$GITHUB_ENV"
digest=$(shasum -a 256 fixture.tar.xz)
echo "zig_macos_arm64_sha256=${digest%% *}" >> scripts/ghostty-version.sh
reject env ZIG_FIXTURE=other sh scripts/ci-toolchain.sh
test -z "$(ls -A .build/tools)"
sh scripts/ci-toolchain.sh
test -x "$(sed 's/^NOMOO_ZIG=//' "$GITHUB_ENV")"

src="$work/.build/upstream/ghostty-$ghostty_version"
build=scripts/build-upstream-ghosttykit.sh
reject sh "$build" # correct version tag, wrong commit
test ! -e "$src"
echo "ghostty_commit=$(git -C origin rev-parse HEAD)" >> scripts/ghostty-version.sh
kit=$(sh "$build")
test "$kit" = "$src/macos/GhosttyKit.xcframework"
test "$(sh "$build")" = "$kit"
echo local > "$src/new-file"
reject sh "$build"
test "$(cat "$src/new-file")" = local
rm "$src/new-file"
echo broken > "$src/.git/index"
reject sh "$build" # failed status must not mean clean

cache="$work/.build/ci-kit/GhosttyKit.xcframework"
mkdir -p "$(dirname "$cache")"
cp -R "$kit" "$cache"
check=scripts/check-ghosttykit.sh
archive=$(sh "$check" --ci-record "$cache")
test "$(sh "$check" --ci-cache "$cache")" = "$archive"
reject env SDK_FIXTURE=other sh "$check" --ci-cache "$cache"
reject env GITHUB_ACTIONS=false sh "$check" --ci-cache "$cache"
echo changed >> "$archive"
reject sh "$check" --ci-cache "$cache"
rm "$cache/macos-arm64/Headers/module.modulemap"
reject sh "$check" "$cache"
echo 'PASS pinned Ghostty checkout, Zig selection and CI cache invalidation'
