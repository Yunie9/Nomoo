#!/bin/sh
# Disposable Git fixture. This never creates refs in the developer checkout.
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
repo=$(mktemp -d "$PWD/.build/test-release.XXXXXX")
trap 'rm -rf "$repo"' EXIT
mkdir -p "$repo/scripts" "$repo/Sources"
cp scripts/ci-tag.sh scripts/ci-assets.sh "$repo/scripts/"
cp Sources/Info.plist "$repo/Sources/"
(
    cd "$repo"
    unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    git init -q -b main
    git config user.name Fixture
    git config user.email fixture@example.invalid
    git add Sources scripts
    git commit -qm fixture
    version=$(plutil -extract CFBundleShortVersionString raw Sources/Info.plist)
    main=$(git rev-parse HEAD)
    for suffix in '' -alpha.1 -beta.2 -rc.3; do
        tag="v$version$suffix"
        git tag -a -m test "$tag"
        test "$(sh scripts/ci-tag.sh "$tag")" = "$main"
    done
    reject() {
        if sh scripts/ci-tag.sh "$@" >/dev/null 2>&1; then
            echo "Unexpectedly accepted $1" >&2
            exit 1
        fi
    }
    git tag "v$version-preview"
    git tag "v$version.1"
    git tag v99.98.97
    reject "v$version-preview"
    reject "v$version.1"
    reject v99.98.97
    reject "v$version-rc.9"
    reject "v$version" extra
    reject "v$version
v$version-rc.3"
    reject HEAD
    git tag "v$version-beta.0"
    git tag "v$version-rc.01"
    reject "v$version-beta.0"
    reject "v$version-rc.01"
    git tag "v$version-rc.5" HEAD:Sources/Info.plist
    reject "v$version-rc.5"
    # A lightweight tag can point to a reviewed commit behind main's tip.
    git tag "v$version-rc.6"
    git commit -qm next --allow-empty
    test "$(sh scripts/ci-tag.sh "v$version-rc.6")" = "$main"
    git switch -qc unrelated
    git commit -qm unrelated --allow-empty
    git tag "v$version-rc.4"
    git switch -q main
    reject "v$version-rc.4"

    # Both CI jobs should export exactly one matching, self-consistent package.
    export RUNNER_TEMP="$repo/runner" GITHUB_OUTPUT="$repo/outputs"
    mkdir -p "$RUNNER_TEMP" .build/releases
    build=$(plutil -extract CFBundleVersion raw Sources/Info.plist)
    arch=$(uname -m)
    commit=$(git rev-parse HEAD)
    write_archive() (
        cd "$package"
        cp BuildInfo.txt Nomoo.app/Contents/Resources/
        zip -q "$name.zip" Nomoo.app/Contents/Resources/BuildInfo.txt
        shasum -a 256 "$name.zip" >"$name.zip.sha256"
    )
    reject_assets() {
        if sh scripts/ci-assets.sh "$mode" >/dev/null 2>&1; then
            echo "Unexpectedly accepted $mode package with $1" >&2
            exit 1
        fi
        test ! -e "$RUNNER_TEMP/artifacts"
    }
    for mode in dev release; do
        channel=upstream-xcode
        bundle=dev.nomoo.preview
        name="Nomoo-$version-$channel-$arch"
        if [ "$mode" = release ]; then
            channel=release
            bundle=dev.nomoo.app
            name="Nomoo-$version-$build-$arch"
            export NOMOO_RELEASE_STAGE="$repo/.build/releases/.$name.123456"
        else
            ln -s "$name.123456" .build/releases/Nomoo-latest-dev
        fi
        package="$repo/.build/releases/$name.123456"
        mkdir -p "$package/Nomoo.app/Contents/Resources"
        printf 'nomoo.%s\n' "version=$version" "build=$build" "architecture=$arch" \
            "channel=$channel" "bundle_id=$bundle" "source.head=$commit" >"$package/BuildInfo.txt"
        write_archive
        : >"$GITHUB_OUTPUT"
        sh scripts/ci-assets.sh "$mode"
        cmp "$package/BuildInfo.txt" "$RUNNER_TEMP/artifacts/BuildInfo.txt"
        grep -Fxq "archive=$name.zip" "$GITHUB_OUTPUT"
        grep -Fxq "digest=$(cut -d' ' -f1 "$package/$name.zip.sha256")" "$GITHUB_OUTPUT"
        mv "$RUNNER_TEMP/artifacts" "$RUNNER_TEMP/$mode"
        : >"$package/stale.zip"
        reject_assets 'an extra ZIP'
        rm "$package/stale.zip"
        : >"$package/$name.zip.sha256"
        reject_assets 'a missing checksum'
        cp "$RUNNER_TEMP/$mode/$name.zip.sha256" "$package/"
        echo 'nomoo.channel=preview-cmux' >>"$package/BuildInfo.txt"
        reject_assets 'an unrelated external manifest'
        write_archive
        reject_assets 'conflicting channels'
    done
)
echo 'PASS release tags, version matching, main ancestry and CI package collection'
