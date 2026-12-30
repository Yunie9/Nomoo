# Changelog

English · [简体中文](docs/zh-CN/CHANGELOG.md) · [Documentation](docs/README.md)

## 0.1.0-alpha.1 · 2026-12-30

[Release notes](docs/releases/v0.1.0-alpha.1/en.md)

First source release. [Build Nomoo Dev from source](README.md#build-and-run). This preview does not include a notarized app.

The developer preview targets Apple Silicon Macs running macOS 14 or later.

### Added

- Organize terminal sessions and files into Workspaces, Desks and Tabs. Drag Tabs to split a pane or move between panes.
- Run your existing shell and coding agents in Ghostty terminals. Search scrollback with ⌘F and follow file references from terminal output.
- Browse and search files in context. Preview Markdown, HTML and common documents, edit source in Monaco or hand a file to another app.
- Use the local `nomoo` CLI to address Tabs by ID, manage layouts, read terminal output, send input and post notifications. The sidebar shows status and unread indicators independently.
- Customize shortcuts, appearance and terminal settings. The interface supports English and Simplified Chinese.
- Run Nomoo Dev alongside Nomoo with [separate settings, Workspaces and terminal snapshots](docs/CONFIGURATION.md#data-locations). If you used an earlier development build, see [upgrading](docs/CONFIGURATION.md#upgrading).

### Preview limitations

- Archiving a Workspace keeps its sessions alive while the original window stays open. After quitting Nomoo, you can recover the layout and saved output, but you must restart running programs yourself. See [session recovery](docs/GETTING-STARTED.md#keep-or-close-a-session).
- Source builds use ad hoc signing for local development. The [distribution process](docs/RELEASING.md) requires a separate Developer ID signature and notarization.
