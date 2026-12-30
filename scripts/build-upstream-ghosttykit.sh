#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
. "$root/scripts/ghostty-version.sh"
upstream="$root/.build/upstream"
source_dir="$upstream/ghostty-$ghostty_version"

if ! xcodebuild -version >&2; then
    printf '%s\n' 'GhosttyKit requires full Xcode. Select it for this build with DEVELOPER_DIR.' >&2
    exit 1
fi
if ! xcrun -sdk macosx metal --version >&2 || ! xcrun -sdk macosx --find metallib >&2; then
    printf '%s\n' 'GhosttyKit requires the Metal Toolchain component for the selected Xcode.' >&2
    exit 1
fi
zig=$(sh "$root/scripts/resolve-zig.sh")

# Keep Git invocations in this checkout even when launched from a Git hook.
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
export GIT_OPTIONAL_LOCKS=0

# Never reset an existing checkout. A failed status query is not a clean tree.
check_source() {
    if [ -L "$1" ] || [ ! -d "$1/.git" ] ||
        ! revision=$(git -C "$1" rev-parse --verify HEAD) || [ "$revision" != "$ghostty_commit" ] ||
        ! changes=$(git -C "$1" status --porcelain --untracked-files=normal) || [ -n "$changes" ]; then
        printf 'Expected a clean Ghostty checkout at %s (%s).\n' "$1" "$ghostty_commit" >&2
        exit 1
    fi
}

if [ ! -e "$source_dir" ] && [ ! -L "$source_dir" ]; then
    mkdir -p "$upstream"
    temporary=$(mktemp -d "$upstream/clone.XXXXXX")
    trap 'rm -rf "$temporary"' EXIT
    trap 'exit 1' HUP INT TERM
    git clone --depth 1 --branch "v$ghostty_version" https://github.com/ghostty-org/ghostty.git "$temporary/source" >&2
    check_source "$temporary/source"
    if [ -e "$source_dir" ] || [ -L "$source_dir" ]; then
        printf 'Another checkout appeared at %s. Retry the build.\n' "$source_dir" >&2
        exit 1
    fi
    mv "$temporary/source" "$source_dir"
else
    check_source "$source_dir"
fi

(
    cd "$source_dir"
    # The comparison build primes a different cache with local archive imports.
    # Keep those packages out of the standard source build and its hash checks.
    export ZIG_GLOBAL_CACHE_DIR="$upstream/zig-cache-$zig_version"
    export ZIG_LOCAL_CACHE_DIR="$PWD/.zig-cache"
    export ZIG_LOCAL_PKG_DIR="$PWD/zig-pkg"
    "$zig" build -Dversion-string="$ghostty_version" -Doptimize=ReleaseFast \
        -Demit-macos-app=false -Demit-xcframework=true -Dxcframework-target=native \
        -Demit-docs=false -Dsentry=false -Di18n=false >&2
)

kit="$source_dir/macos/GhosttyKit.xcframework"
archive=$(sh "$root/scripts/check-ghosttykit.sh" --native "$kit")
for header in ghostty.h module.modulemap; do
    cmp "$source_dir/include/$header" "$(dirname "$archive")/Headers/$header" >&2
done
printf '%s\n' "$kit"
