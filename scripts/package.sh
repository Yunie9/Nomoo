#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

usage() {
    echo 'Usage: sh scripts/package.sh --check-dev | --standard | --preview | --upstream-candidate | --check-release | --release'
}
if [ "$#" != 1 ]; then usage >&2; exit 2; fi
if [ "$1" = --help ]; then usage; exit 0; fi

# Each value occupies exactly one line of BuildInfo.txt or an Info.plist field.
validate() {
    if printf '%s\n' "$2" | LC_ALL=C awk -v regex="$3" 'NR != 1 || $0 !~ regex { exit 1 }'; then return; fi
    printf 'Invalid %s. Expected %s.\n' "$1" "$3" >&2
    exit 2
}
version=$(plutil -extract CFBundleShortVersionString raw Sources/Info.plist)
build=$(plutil -extract CFBundleVersion raw Sources/Info.plist)
validate CFBundleShortVersionString "$version" '^[0-9]+[.][0-9]+[.][0-9]+$'
validate CFBundleVersion "$build" '^[1-9][0-9]*$'
release=false
# Forks can override this URL. An explicit empty value keeps local builds offline.
export NOMOO_PROJECT_URL="${NOMOO_PROJECT_URL-https://github.com/Yunie9/Nomoo}"
if [ -n "${NOMOO_PROJECT_URL:-}" ]; then
    validate NOMOO_PROJECT_URL "$NOMOO_PROJECT_URL" '^https://github[.]com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'
fi
. ./scripts/ghostty-version.sh
official_commit=$ghostty_commit
test "$(plutil -extract NomooGhosttyVersion raw Sources/Info.plist)" = "$ghostty_version"
audited_archive_sha=d914e7b5201e700ea4637a6e6f0fe4933d18e5e4af072cf458f2653ce628f319
audited_shader_sha=a9cf891d0c945f744e08adcf492ef59f5135307b1ca6331a6afb5d39d574603b
arch="$(uname -m)"
case "${1:-}" in
    --preview)
        engine=cmux
        channel=preview-cmux
        engine_commit=cb1ef7091cdef0b581ee2cbd83742b653253523e
        build_variant=pinned-comparison-archive
        download_sha=413515af9e3739068f91bae98bc33fa1d89d4ea20b35d0fa96b317379bb17ae2
        ;;
    --check-dev|--standard|--release|--check-release|--stage-release)
        engine=upstream
        channel=upstream-xcode
        if [ "$1" != --standard ] && [ "$1" != --check-dev ]; then
            release=true
            channel=release
        fi
        engine_commit=$official_commit
        build_variant=standard-xcode-metal
        download_sha=none
        ;;
    --upstream-candidate)
        engine=upstream
        channel=upstream-candidate
        : "${NOMOO_GHOSTTYKIT:?Set NOMOO_GHOSTTYKIT to the locally built upstream GhosttyKit.xcframework.}"
        : "${NOMOO_GHOSTTY_SOURCE_COMMIT:?Set NOMOO_GHOSTTY_SOURCE_COMMIT to the source revision for this toolkit.}"
        engine_commit=$NOMOO_GHOSTTY_SOURCE_COMMIT
        build_variant=${NOMOO_GHOSTTY_BUILD_VARIANT:-local-source}
        validate NOMOO_GHOSTTY_SOURCE_COMMIT "$engine_commit" '^[0-9a-f]{40}$'
        validate NOMOO_GHOSTTY_BUILD_VARIANT "$build_variant" '^[a-zA-Z0-9][a-zA-Z0-9._+-]*$'
        case "$build_variant" in
            ci-xcode-metal-cache|standard-xcode-metal|pinned-comparison-archive)
                echo 'Choose a distinct build variant for a local candidate.' >&2
                exit 2 ;;
        esac
        if [ -n "${NOMOO_GHOSTTY_SHADER_SHA256:-}" ]; then
            validate NOMOO_GHOSTTY_SHADER_SHA256 "$NOMOO_GHOSTTY_SHADER_SHA256" '^[0-9a-f]{64}$'
        fi
        download_sha=none
        ;;
    *)
        usage >&2
        exit 2
        ;;
esac

clean_source() {
    test -e .git && git rev-parse --verify HEAD >/dev/null || exit 1
    changes=$(git status --porcelain --untracked-files=all)
    test -z "$changes" || { echo 'Release requires a clean checkout.' >&2; exit 1; }
}

if "$release"; then
    export NOMOO_RELEASE_SIGNING=${NOMOO_RELEASE_SIGNING:-adhoc}
    validate NOMOO_RELEASE_SIGNING "$NOMOO_RELEASE_SIGNING" '^(adhoc|developer-id)$'
fi

# Check the source snapshot before starting a potentially long engine build.
for resource in LICENSE third-party/NOTICES.md third-party/Ghostty-LICENSE CLI/Package.resolved \
                Sources/m0.ghostty benchmarks/history.sh Sources/en.lproj/Localizable.strings Sources/en.lproj/ServicesMenu.strings \
                Sources/zh-Hans.lproj/Localizable.strings Sources/zh-Hans.lproj/ServicesMenu.strings \
                third-party/Codicons-LICENSE.txt third-party/Codicons-LICENSE-CODE.txt \
                Sources/NomooCode.html Sources/MonacoNotices.txt Sources/NomooMarkdown.html Sources/MarkdownNotices.txt; do
    if [ ! -s "$resource" ]; then
        printf 'Missing or empty package input: %s\n' "$resource" >&2
        exit 1
    fi
done

case "$1" in
    --stage-release)
        # GitHub provides signing secrets only to the subsequent, separate step.
        test "${GITHUB_ACTIONS:-}" = true && test -n "${GITHUB_ENV:-}" || exit 2
        clean_source ;;
    --check-dev|--check-release)
        sh scripts/ci.sh --static
        exec sh scripts/check-release.sh "$1" ;;
    --release)
        sh scripts/check-release.sh ;;
esac
if "$release"; then release_head=$(git rev-parse --verify HEAD); fi

mkdir -p .build/releases
release_name="Nomoo-$version-$channel-$arch"
if "$release"; then release_name="Nomoo-$version-$build-$arch"; fi
stage="$(mktemp -d "$PWD/.build/releases/.$release_name.XXXXXX")"
cleanup() { [ ! -d "$stage" ] || rm -rf "$stage"; }
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

if [ "$engine" = cmux ]; then
    download=".build/kit/$engine_commit.tar.gz"
    if [ ! -f "$download" ]; then
        sh scripts/fetch-ghosttykit.sh
    fi
    printf '%s  %s\n' "$download_sha" "$download" | shasum -a 256 -c
    tar -xf "$download" -C "$stage" GhosttyKit.xcframework/macos-arm64_x86_64
    kit="$stage/GhosttyKit.xcframework"
elif [ "$channel" = upstream-xcode ] && [ -n "${NOMOO_CI_GHOSTTYKIT:-}" ]; then
    # Only a development build may opt into the workflow's exact-key cache.
    # The release path always compiles its own pinned upstream checkout.
    kit=$(cd "$NOMOO_CI_GHOSTTYKIT" && pwd)
    build_variant=ci-xcode-metal-cache
elif [ "$channel" = upstream-xcode ] || "$release"; then
    kit="$(sh scripts/build-upstream-ghosttykit.sh)"
else
    kit="$(cd "$NOMOO_GHOSTTYKIT" && pwd)"
fi

if [ "$build_variant" = ci-xcode-metal-cache ] && [ "$channel" = upstream-xcode ]; then
    library=$(sh scripts/check-ghosttykit.sh --ci-cache "$kit")
else
    library=$(sh scripts/check-ghosttykit.sh "$kit")
fi
library_sha=$(shasum -a 256 < "$library")
library_sha=${library_sha%% *}

app="$stage/Nomoo.app"
if [ "$channel" = upstream-xcode ] || "$release"; then
    xcodebuild -project Nomoo.xcodeproj -scheme Nomoo -configuration Release \
        -destination 'generic/platform=macOS' -derivedDataPath "$PWD/.build/xcode/$arch" \
        "ARCHS=$arch" "CONFIGURATION_BUILD_DIR=$stage" CODE_SIGNING_ALLOWED=NO \
        "NOMOO_GHOSTTYKIT_ARCHIVE=$library" "NOMOO_GHOSTTYKIT_HEADERS=$(dirname "$library")/Headers" build
else
    unset NOMOO_WORKSPACE_SMOKE NOMOO_TERMINAL_LIFECYCLE_SMOKE NOMOO_INPUT_SMOKE \
        NOMOO_FILE_SAMPLE NOMOO_LIFECYCLE_SAMPLE NOMOO_SOAK_BENCHMARK NOMOO_SWITCH_BENCHMARK
    NOMOO_ENGINE="$engine" NOMOO_GHOSTTYKIT="$kit" NOMOO_APP_PATH="$app" sh scripts/build.sh
fi

resources="$app/Contents/Resources"
parser_license=.build/cli/checkouts/swift-argument-parser/LICENSE.txt
cmp .build/cli/release/nomoo "$app/Contents/Helpers/nomoo"
install -m 0644 LICENSE "$resources/Nomoo-LICENSE.txt"
install -m 0644 third-party/NOTICES.md "$resources/ThirdPartyNotices.md"
install -m 0644 third-party/Codicons-LICENSE.txt third-party/Codicons-LICENSE-CODE.txt "$resources/"
install -m 0644 CLI/Package.resolved "$resources/CLI-Package.resolved"
install -m 0644 "$parser_license" "$resources/Swift-Argument-Parser-LICENSE.txt"
notice_scope=base-license
if [ "$engine_commit" = "$official_commit" ]; then
    notices="$resources/Ghostty-Third-Party"
    install -d "$notices"
    install -m 0644 third-party/ghostty-$ghostty_version/*.txt third-party/ghostty-$ghostty_version/*.md \
        third-party/ghostty-$ghostty_version/SHA256SUMS "$notices/"
    notice_scope=pinned-source-notices
    if [ "$channel" = upstream-candidate ] && [ "$arch" = arm64 ] &&
        [ "$build_variant" = upstream-with-official-release-shader ] && [ "$library_sha" = "$audited_archive_sha" ]; then
        cp third-party/Ghostty-1.4.0-arm64-candidate-audit.md "$notices/Audited-Arm64-Candidate.md"
        notice_scope=matched-arm64-candidate-archive
    fi
fi

plist="$app/Contents/Info.plist"
if "$release"; then
    rm -f "$app/Contents/Helpers/nomoo-dev"
    plutil -replace CFBundleIdentifier -string dev.nomoo.app "$plist"
    plutil -replace CFBundleName -string Nomoo "$plist"
    plutil -replace CFBundleDisplayName -string Nomoo "$plist"
    plutil -replace NSServices.0.NSPortName -string Nomoo "$plist"
    plutil -replace NSServices.0.NSMenuItem.default -string 'Open in Nomoo' "$plist"
fi
test "$(plutil -extract CFBundleShortVersionString raw "$plist")" = "$version"
test "$(plutil -extract CFBundleVersion raw "$plist")" = "$build"
plutil -replace NomooBuildChannel -string "$channel" "$plist"
if [ -n "${NOMOO_PROJECT_URL:-}" ]; then
    plutil -insert NomooProjectURL -string "$NOMOO_PROJECT_URL" "$plist"
fi

{
    printf 'nomoo.build=%s\nnomoo.bundle_id=%s\n' "$build" "$(plutil -extract CFBundleIdentifier raw "$plist")"
    printf 'nomoo.version=%s\nnomoo.channel=%s\nnomoo.architecture=%s\n' "$version" "$channel" "$arch"
    if "$release"; then printf 'nomoo.signing=%s\n' "$NOMOO_RELEASE_SIGNING"; fi
    # An exported source directory may live inside an unrelated Git checkout.
    if [ -e .git ]; then
        printf 'nomoo.source.head=%s\n' "$(git rev-parse -q --verify HEAD || printf 'uncommitted')"
        changes=$(git status --porcelain --untracked-files=all)
        if [ -n "$changes" ]; then printf 'nomoo.source.local_changes=yes\n'; fi
    else
        printf 'nomoo.source.head=unavailable\n'
    fi
    printf 'ghostty.declared_source_commit=%s\nghostty.download_sha256=%s\nghostty.archive_sha256=%s\n' \
        "$engine_commit" "$download_sha" "$library_sha"
    printf 'ghostty.build_variant=%s\nghostty.notice_scope=%s\n' "$build_variant" "$notice_scope"
    if [ "$notice_scope" = matched-arm64-candidate-archive ]; then
        printf 'ghostty.shader_sha256=%s\n' "$audited_shader_sha"
    fi
    if [ "$channel" = upstream-candidate ] && [ -n "${NOMOO_GHOSTTY_SHADER_SHA256:-}" ]; then
        printf 'ghostty.declared_shader_sha256=%s\n' "$NOMOO_GHOSTTY_SHADER_SHA256"
    fi
    printf 'cli.package_lock_sha256=%s\n' "$(shasum -a 256 CLI/Package.resolved | awk '{print $1}')"
} > "$resources/BuildInfo.txt"
if [ "$engine" = cmux ]; then rm -rf "$kit"; fi
if "$release"; then
    clean_source
    test "$(git rev-parse --verify HEAD)" = "$release_head" || { echo 'HEAD changed during build.' >&2; exit 1; }
fi
if [ "$1" = --stage-release ]; then
    python3 -I scripts/verify-package.py --assembled "$app" release
    printf 'NOMOO_RELEASE_STAGE=%s\n' "$stage" >> "$GITHUB_ENV"
    trap - EXIT
    exit 0
fi
sh scripts/finish-package.sh "$stage" "$channel"
