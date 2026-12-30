#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
work=$(mktemp -d "$PWD/.build/menu.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp -R Sources/*.lproj "$work/"
cp Sources/NomooCode.html "$work/"
echo 'let x = 1' >"$work/fixture.swift"
swiftc -module-cache-path .build/swift-cache -parse-as-library Sources/ApplicationMenu.swift Sources/ApplicationHelp.swift Sources/WindowGlass.swift Sources/File*.swift Sources/AppSettings.swift Sources/ConfigurationDocuments.swift Sources/WorkspaceState.swift Sources/AppearanceSettings.swift Sources/TerminalConfig.swift Sources/TerminalAppearance.swift Sources/DocumentPane.swift Sources/MonacoHost.swift Sources/QuickNavigation.swift CLI/Shared/WorkspaceRootResolver.swift CLI/Shared/NomooProfile.swift Tests/EditorMenuSmoke.swift -o "$work/EditorMenuSmoke"
"$work/EditorMenuSmoke"
"$work/EditorMenuSmoke" --zh
