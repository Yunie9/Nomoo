#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
work="$(mktemp -d "$PWD/.build/panel.XXXXXX")"
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
cp Sources/NomooCode.html Sources/NomooMarkdown.html "$work/"
cp -R Sources/*.lproj "$work/"
swiftc -parse-as-library Sources/WindowGlass.swift Sources/File*.swift Sources/WorkspaceState.swift Sources/DocumentPane.swift \
    Sources/MonacoHost.swift Sources/QuickNavigation.swift CLI/Shared/WorkspaceRootResolver.swift Tests/FilePanelSmoke.swift -o "$work/FilePanelSmoke"
"$work/FilePanelSmoke"
