#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
if command -v gofmt >/dev/null; then export NOMOO_TEST_GOFMT=1; fi
work=$(mktemp -d "$PWD/.build/format.XXXXXX")
trap 'rm -rf "$work"' EXIT
cp Sources/NomooCode.html Sources/NomooMarkdown.html "$work/"
swiftc -module-cache-path .build/swift-cache -parse-as-library Sources/WindowGlass.swift Sources/File*.swift Sources/WorkspaceState.swift Sources/DocumentPane.swift Sources/MonacoHost.swift Sources/QuickNavigation.swift CLI/Shared/WorkspaceRootResolver.swift Tests/FormattingSmoke.swift -o "$work/FormattingSmoke"
"$work/FormattingSmoke"
