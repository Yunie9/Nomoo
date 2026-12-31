#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
kit=${NOMOO_GHOSTTYKIT:-.build/kit/GhosttyKit.xcframework}
engine=${NOMOO_ENGINE:-cmux}
case "$engine" in
    cmux) set -- -D CMUX_GHOSTTYKIT ;;
    upstream) set -- ;;
    *) printf '%s\n' "Expected NOMOO_ENGINE=cmux or upstream." >&2; exit 2 ;;
esac
lib=$(sh scripts/check-ghosttykit.sh "$kit")
headers="$(dirname "$lib")/Headers"
app=${NOMOO_APP_PATH:-.build/Nomoo.app}
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources" .build
icon_work="$(mktemp -d "$PWD/.build/icons.XXXXXX")"
trap 'rm -rf "$icon_work"' EXIT
trap 'exit 1' HUP INT TERM
iconset="$icon_work/Nomoo.iconset"
cp Sources/Info.plist "$app/Contents/Info.plist"
cp Sources/NomooCode.html Sources/MonacoNotices.txt Sources/m0.ghostty Sources/NomooMarkdown.html Sources/MarkdownNotices.txt "$resources/"
cp -R Sources/zh-Hans.lproj Sources/en.lproj "$resources/"
cp third-party/Ghostty-LICENSE "$resources/"
sh scripts/build-icon.sh brand/AppIcon.appiconset "$iconset" "$resources/Nomoo.icns"
if [ "${NOMOO_WORKSPACE_SMOKE:-0}" = 1 ]; then
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier dev.nomoo.tests.workspace' "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName Nomoo Workspace Tests' "$app/Contents/Info.plist"
    entry=Tests/WorkspaceSmoke.swift
elif [ "${NOMOO_TERMINAL_LIFECYCLE_SMOKE:-0}" = 1 ]; then
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier dev.nomoo.tests.ptyLifetimes' "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName Nomoo Terminal Lifecycle Tests' "$app/Contents/Info.plist"
    entry=Tests/TerminalLifecycleSmoke.swift
elif [ "${NOMOO_INPUT_SMOKE:-0}" = 1 ]; then
    entry=Tests/InputSmoke.swift
elif [ "${NOMOO_FILE_SAMPLE:-0}" = 1 ]; then
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier dev.nomoo.benchmark.files' "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName Nomoo File Lifecycle' "$app/Contents/Info.plist"
    entry=benchmarks/FileLifecycle.swift
elif [ "${NOMOO_LIFECYCLE_SAMPLE:-0}" = 1 ]; then
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier dev.nomoo.benchmark.lifecycle' "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName Nomoo Workspace Lifecycle' "$app/Contents/Info.plist"
    entry=benchmarks/WorkspaceLifecycle.swift
elif [ "${NOMOO_SOAK_BENCHMARK:-0}" = 1 ]; then
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier dev.nomoo.benchmark.soak' "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName Nomoo Soak Benchmark' "$app/Contents/Info.plist"
    entry=benchmarks/SoakBenchmark.swift
elif [ "${NOMOO_SWITCH_BENCHMARK:-0}" = 1 ]; then
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier dev.nomoo.benchmark.switch' "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c 'Set :CFBundleDisplayName Nomoo Switch Benchmark' "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c 'Add :NSScreenCaptureUsageDescription string Observe the visible frame of the dedicated Nomoo timing window.' "$app/Contents/Info.plist"
    entry=benchmarks/SwitchLatency.swift
    set -- "$@" -framework ScreenCaptureKit
else
    sh scripts/build-cli.sh Release
    install -d "$app/Contents/Helpers"
    install -m 0755 .build/xcode-cli/Release/nomoo "$app/Contents/Helpers/nomoo"
    ln -sf nomoo "$app/Contents/Helpers/nomoo-dev"
    cp benchmarks/history.sh "$resources/"
    entry=Sources/main.swift
fi

# All products use the same modules. Only the entry point and resources vary.
set -- "$@" CLI/Shared/*.swift "$entry"
for source in Sources/*.swift; do
    [ "$source" = Sources/main.swift ] || set -- "$@" "$source"
done
# Bound compiler parallelism on development machines with many CPU cores.
swiftc -O -j 3 -target "$(uname -m)-apple-macos14.0" -module-cache-path .build/swift-cache -I "$headers" "$@" "$lib" \
    -framework AppKit -framework Carbon -framework CoreText -framework CoreGraphics \
    -framework Metal -framework QuartzCore -framework IOSurface -framework IOKit \
    -framework CoreServices -framework OpenGL -framework UniformTypeIdentifiers -lc++ \
    -o "$app/Contents/MacOS/Nomoo"
codesign --force --sign - "$app"
printf '%s\n' "$app"
