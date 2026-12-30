#!/bin/sh
# CI and editor maintenance only. Normal macOS builds use the checked-in files.
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
work=$(mktemp -d "$PWD/.build/check-editors.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
mkdir -p "$work/Sources" "$work/Build"
for editor in Markdown Monaco; do
    dir="$work/Build/$editor"
    mkdir "$dir"
    cp "Build/$editor/"*.js "Build/$editor/"*.json "Build/$editor/build.mjs" "$dir/"
    if [ "$editor" = Markdown ]; then cp Build/Markdown/editor.css "$dir/"; fi
    (
        cd "$dir"
        npm ci --ignore-scripts --no-audit --no-fund
        case "$editor" in
            Markdown) node build.mjs ;;
            Monaco) node build.mjs "$PWD/node_modules" ;;
        esac
    )
done
for name in NomooMarkdown.html MarkdownNotices.txt NomooCode.html MonacoNotices.txt; do
    if ! cmp -s "$work/Sources/$name" "Sources/$name"; then
        echo "Stale Sources/$name. Regenerate using Build/Markdown/README.md or Build/Monaco/README.md." >&2
        exit 1
    fi
done
echo 'PASS bundled editors and third-party notices'
