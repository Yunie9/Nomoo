#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
commit=cb1ef7091cdef0b581ee2cbd83742b653253523e
checksum=413515af9e3739068f91bae98bc33fa1d89d4ea20b35d0fa96b317379bb17ae2
tag="xcframework-${commit}-crashsubdir-cmux-crash-sentry-off-noi18n-v2"
mkdir -p .build/kit
archive=".build/kit/$commit.tar.gz"
if ! printf '%s  %s\n' "$checksum" "$archive" | shasum -a 256 -c --status; then
    curl --fail --location --retry 2 -o "$archive.part" \
        "https://github.com/manaflow-ai/ghostty/releases/download/$tag/GhosttyKit.xcframework.tar.gz"
    printf '%s  %s\n' "$checksum" "$archive.part" | shasum -a 256 -c
    mv "$archive.part" "$archive"
fi
tar -xzf "$archive" -C .build/kit
printf 'GhosttyKit %s\n' "$commit" > .build/kit/engine-version
