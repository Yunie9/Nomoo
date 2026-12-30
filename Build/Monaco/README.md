# Monaco source editor

English · [简体中文](../../docs/zh-CN/MONACO.md) · [Documentation](../../docs/README.md)

Text, code, Markdown source and HTML source all use the same offline Monaco editor. [Milkdown](../Markdown/README.md) handles Markdown preview and rich text editing. HTML previews use a separate WebView with page scripts disabled.

## Rebuild the resources

A normal app build copies `Sources/NomooCode.html` and `Sources/MonacoNotices.txt` directly and requires no Node.js installation. After changing the editor or updating dependencies, use Node.js and npm from the repository root to regenerate both files.

```sh
(
  set -eu
  mkdir -p .build
  dir=$(mktemp -d "$PWD/.build/monaco.XXXXXX")
  trap 'rm -rf "$dir"' EXIT
  cp Build/Monaco/package*.json "$dir/"
  npm ci --prefix "$dir" --ignore-scripts --no-audit --no-fund
  node Build/Monaco/build.mjs "$dir/node_modules"
  sh scripts/check-editors.sh
)
```

The [build script](build.mjs) checks direct dependency versions against [package.json](package.json), selects languages and editing features, and embeds scripts, styles, icons and workers in the HTML. The [resource check](../../scripts/check-editors.sh) reinstalls each editor's dependencies from its lockfile, generates the resources in a temporary directory and compares HTML and notices byte for byte. Review changes to the lockfile and generated files together when updating dependencies.

## Runtime

- [MonacoHost](../../Sources/MonacoHost.swift) creates a nonpersistent WKWebView the first time a window displays source. Panes in that window share the view. Its hit testing excludes headers, dividers and terminals. The standalone Files panel manages its own view.
- Each source Tab has an independent model. Switching Tabs preserves the cursor and scroll position. Swift synchronizes incremental draft changes using UTF-16 offsets. An explicit save or switch to preview checks the full text.
- Each window caches up to 16 hidden models. Closing a Tab removes its model. After all source views have been hidden for 20 seconds, the window releases the shared view and its models. Reopening a view restores the native draft. Undo history lasts only as long as the model.
- Content is passed as a WebKit argument. The content security policy limits script, worker and resource origins. The editor runs without an HTTP server, remote scripts, extensions or language servers. File extensions determine the language. Unknown formats use plain text.

## Local settings

Theme, font and background follow the global appearance. This example for [`settings.jsonc`](../../docs/CONFIGURATION.md#data-locations) sets the default indentation to two spaces, uses four for Swift and disables automatic indentation detection.

```jsonc
{
  "editor": {
    "tabSize": 2,
    "detectIndentation": false,
    "wordWrap": "on",
    "[swift]": { "editor.tabSize": 4 }
  }
}
```

When word wrap is set to Default, the editor uses `editor.wrapLines`. Column wrapping uses `editor.wordWrapColumn`, which defaults to 80. Additional editor shortcuts and their conditions live in `editor.rules` in `keybindings.jsonc`. See [keyboard shortcuts](../../docs/KEYBINDINGS.md) for app and terminal conflicts. After a manual edit, press ⇧⌘, to [reload the configuration](../../docs/CONFIGURATION.md).

## Formatting

Press **⌘⌥L** in an editable source view or use the context menu. With no selection, this formats the entire document. A single continuous selection is passed to the formatter as a standalone fragment, so select a complete syntactic unit when possible. Press **⌘Z** to undo the change in one step or **⌘S** to save.

Monaco's bundled language services format JSON and JSONC, HTML and HTM, and CSS, SCSS and Less. The current window creates a formatting worker on demand and releases it after 20 seconds of inactivity.

For other formats, enter external commands in **Settings → Editor → Formatting** or merge this top-level `formatters` array into `settings.jsonc`.

```json
{
  "formatters": [
    "go = gofmt",
    "js,jsx,ts,tsx = prettier --stdin-filepath {target}",
    "py = ruff format -"
  ]
}
```

- External rules take precedence over built-in rules. Install the tools separately. Absolute paths are supported. Quote arguments that contain spaces. Nomoo starts the executable directly in the source file's directory without invoking a shell.
- Standard input contains the UTF-8 draft or selection. Standard output should contain only the replacement text. `{target}` expands to the absolute source path. Use trusted tools and project configurations and avoid arguments that write directly to the file.
- Commands time out after 10 seconds. Input and output are each limited to 1 MiB. Nomoo discards the result if the command fails or the draft changes while waiting.

Choose the relevant [editor tests](../../Tests/README.md) for menus and shortcuts, formatting, switching panes and releasing models.
