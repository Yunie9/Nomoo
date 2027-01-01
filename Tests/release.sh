#!/bin/sh
# Disposable Git fixture. This never creates refs in the developer checkout.
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
repo=$(mktemp -d "$PWD/.build/test-release.XXXXXX")
trap 'rm -rf "$repo"' EXIT
mkdir -p "$repo/scripts" "$repo/Sources"
cp scripts/release.py scripts/release.sh scripts/ci-tag.sh scripts/ci-assets.sh "$repo/scripts/"
cp Sources/Info.plist "$repo/Sources/"
(
    cd "$repo"
    unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_COMMON_DIR
    # A caller's command-line push URL must never redirect the disposable remote.
    unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
    export GIT_ALLOW_PROTOCOL=file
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

    (
        mkdir -p docs/releases docs/zh-CN
        for f in docs/releases/README.md docs/releases/README.zh-CN.md; do
            printf '# Notes\n| v0.0.1 |\n\nExample: https://github.com/Yunie9/Nomoo/blob/v100.0.0/docs/releases/v100.0.0/zh-CN.md\n' > "$f"
        done
        for f in CHANGELOG.md docs/zh-CN/CHANGELOG.md; do
            printf '# Changes\n## 0.0.1\n' > "$f"
        done
        git commit -qm "fix: private subject" --allow-empty
        sh scripts/release.sh 100.0.0 --draft-notes >/dev/null
        grep -Fq 'Fixes' docs/releases/v100.0.0/en.md
        grep -Fq '问题修复' docs/releases/v100.0.0/zh-CN.md
        grep -Fq '## 100.0.0' CHANGELOG.md
        grep -Fq '| v100.0.0 |' docs/releases/README.zh-CN.md
        if grep -Fq 'private subject' docs/releases/v100.0.0/*.md; then exit 1; fi
        if sh scripts/release.sh 100.0.0 --check-notes 2>/dev/null; then exit 1; fi
        if sh scripts/release.sh 100.0.0 --draft-notes 2>/dev/null; then exit 1; fi
        rm -rf docs CHANGELOG.md
    )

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
    unset NOMOO_RELEASE_SIGNING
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
        if [ "$mode" = release ]; then
            write_archive
            reject_assets 'missing signing mode'
            echo nomoo.signing=adhoc >>"$package/BuildInfo.txt"
            write_archive
            export NOMOO_RELEASE_SIGNING=developer-id
            reject_assets 'wrong signing mode'
            unset NOMOO_RELEASE_SIGNING
        fi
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
    # Sign and push only to a disposable local remote. The dry run must leave HEAD intact.
    (
        printf "%s\n" /.build/ /runner/ /outputs >> .git/info/exclude
        git init -q --bare .git/remote
        git remote add origin "$repo/.git/remote"
        git push -q origin main
        ssh-keygen -q -t ed25519 -N '' -f .git/test-key
        git config gpg.format ssh
        git config user.signingkey "$repo/.git/test-key"
        mkdir -p docs/zh-CN docs/releases
        touch CHANGELOG.md docs/zh-CN/CHANGELOG.md docs/releases/README.md docs/releases/README.zh-CN.md
        echo 'test "$1" = --static' > scripts/ci.sh
        git add CHANGELOG.md docs scripts/ci.sh
        git commit -qm setup
        git push -q origin main
        before=$(git rev-parse HEAD)
        build=$(plutil -extract CFBundleVersion raw Sources/Info.plist)
        tag=v98.1.0-beta.2
        mkdir -p "docs/releases/$tag"
        echo "[Chinese](https://github.com/Yunie9/Nomoo/blob/$tag/docs/releases/$tag/zh-CN.md)" >"docs/releases/$tag/en.md"
        if sh scripts/release.sh "$tag" --dry-run 2>/dev/null; then exit 1; fi
        echo test > "docs/releases/$tag/zh-CN.md"
        # Remote-only tags must be checked even on a shallow release checkout.
        git --git-dir=.git/remote tag v98.1.0-beta.10 main
        if sh scripts/release.sh "$tag" --dry-run 2>.git/rejection; then exit 1; fi
        grep -Fq 'must be newer than remote tag v98.1.0-beta.10' .git/rejection
        git --git-dir=.git/remote tag -d v98.1.0-beta.10
        git --git-dir=.git/remote tag v98.1.0-alpha.10 main
        python3 -I - <<'PYTEST'
import runpy
key = runpy.run_path("scripts/release.py")["precedence"]
versions = ["v0.0.1", "v0.1.0-alpha.1", "v0.1.0-alpha.10", "v0.1.0-beta.1",
            "v0.1.0-rc.1", "v0.1.0", "v0.1.1", "v0.1.10", "v0.2.0"]
assert all(key(a) < key(b) for a, b in zip(versions, versions[1:]))
PYTEST
        sh scripts/release.sh "$tag" --dry-run
        test "$(git rev-parse HEAD)" = "$before"
        git diff --exit-code
        sh scripts/release.sh "${tag#v}"
        test "$(plutil -extract CFBundleVersion raw Sources/Info.plist)" = "$((build + 1))"
        test "$(git --git-dir=.git/remote rev-parse refs/heads/main)" = "$(sh scripts/ci-tag.sh "$tag")"
        test "$(git --git-dir=.git/remote rev-parse "refs/tags/$tag")" = "$(git rev-parse "$tag")"
        git cat-file tag "$tag" | grep -q 'BEGIN SSH SIGNATURE'
        if sh scripts/release.sh "$tag" 2>/dev/null; then exit 1; fi
    )
)
echo 'PASS release tags, version matching, main ancestry and CI package collection'
