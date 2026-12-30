# Markdown preview and rich text editing

English · [简体中文](../../docs/zh-CN/MARKDOWN.md) · [Documentation](../../docs/README.md)

Markdown files open in preview mode. Click Edit to use the Milkdown rich text editor. Heading navigation and visual editing share one document. [Monaco](../Monaco/README.md) handles the source view.

## Rebuild the resources

A normal app build copies `Sources/NomooMarkdown.html` and `Sources/MarkdownNotices.txt` directly and requires no Node.js installation. After changing the editor or updating dependencies, use Node.js and npm from the repository root to regenerate both files.

```sh
(
  set -eu
  mkdir -p .build
  dir=$(mktemp -d "$PWD/.build/markdown.XXXXXX")
  trap 'rm -rf "$dir"' EXIT
  cp Build/Markdown/package*.json Build/Markdown/build.mjs Build/Markdown/editor.* "$dir/"
  npm ci --prefix "$dir" --ignore-scripts --no-audit --no-fund
  (cd "$dir" && node build.mjs)
  sh scripts/check-editors.sh
)
```

The [build script](build.mjs) uses esbuild to bundle Milkdown, CommonMark, GFM, edit history and styles in a single HTML file. It collects license notices for the modules included in the bundle. The [resource check](../../scripts/check-editors.sh) rebuilds both editors in a temporary directory and compares the HTML and notices byte for byte. Review changes to the lockfile and generated files together when updating dependencies.

## Runtime

[DocumentPane](../../Sources/DocumentPane.swift) creates a nonpersistent WKWebView when a preview becomes visible. The document is passed as a WebKit argument. The content security policy allows only bundled scripts with approved hashes and inline styles. It blocks network resources, subframes and forms. Native opening rules handle links.

Nomoo briefly retains previews when switching Tabs or Desks so you can switch back quickly. Before releasing an editable preview, the native layer checks for unsynchronized input. Switching to source or closing the Tab tears down the preview. Swift handles drafts, saving and conflict detection.

Follow the [test guide](../../Tests/README.md) to run the workspace tests with `--links` and `--editor-close`. Check heading navigation, switching to source, restoring drafts and synchronizing input on close.
