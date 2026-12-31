# Changelog

English · [简体中文](docs/zh-CN/CHANGELOG.md) · [Documentation](docs/README.md)

## 0.1.0

[Release notes](docs/releases/v0.1.0/en.md)

- Nomoo Dev shows a DEV label in the sidebar and provides a separate `nomoo-dev` command. Hiding the sidebar frees the space next to the window controls for Tabs.
- Stable builds now include an ad-hoc signed Apple Silicon ZIP, checksum and build manifest. The app has no Apple notarization. See [first launch](docs/Packaging.md#installing-nomoo).
- The CLI now explains why a pane split failed. A failed terminal launch from the CLI no longer opens a dialog that blocks the next command.
- Narrow panes group split and new-tab controls under **…**. With the sidebar hidden, tabs move below the window controls when they would otherwise be obscured.
- The offline guide now explains CLI notifications, local privacy settings and when archived terminals keep running.
- Clear saved terminal output in the background. Shell command history stays intact.
- Stage window and CLI close operations in the background. Recheck editor input before replacing the saved layout so a late edit cancels the close and keeps the draft open.
- Reopen and delete archived workspaces in the background. Check both layout files before stopping jobs for deletion so a blocked archive write leaves them running.
- Report a failed terminal history export when the plain text fallback also fails. Keep the previous snapshot for retry.
- Save the layout in the background and recheck the job before a CLI close interrupts it. Retry idle Monaco cleanup once after a failed input acknowledgement.
- Save terminal history in the background when closing a window or archiving a workspace from the sidebar or CLI. Archive layout writes also run in the background. Terminals in other workspaces remain available. Changes in other windows autosave after the archive completes. If the CLI disconnects or times out during the history write, keep the workspace open. Recheck editor drafts before closing a window.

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
