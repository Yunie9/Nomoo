[简体中文](https://github.com/Yunie9/Nomoo/blob/v0.1.1/docs/releases/v0.1.1/zh-CN.md)

**Nomoo 0.1.1 · Apple Silicon · macOS 14 or later**

Drag a running terminal into another Workspace, or move a whole Desk with its splits intact. Your commands keep running in their original directories.

### Organize your Workspaces

- Drag Workspaces and Desks to reorder them within a window. Drop a tab on a Desk in the sidebar, or on a Workspace title to use its last selected Desk.
- If a Desk has multiple tabs, drag one below the sidebar list to create a Desk in the same Workspace. **Double-click the empty space** to create a Desk in the last Workspace.
- Click a Workspace or Desk to select it. Double-click to also expand or collapse it. Click the arrow to change the list without switching tasks. Use the context menu or pencil button to rename it.
- Tabs adjust to their titles. Scroll horizontally or use the dropdown to reach tabs that no longer fit.

### Keep Files and Activity beside your terminal

**⇧⌘E** and **⇧⌘A** still open floating panels. Choose **Open in Tab** to keep your current search, then drag the tab beside a terminal to split the pane.

Click a file to see details. Double-click or press Return to open it. Narrow panes hide the details. Search includes dotfiles like `.env` and files under hidden folders like `.github`. Results show names and folders on separate lines. Use ⌘ or ⇧ to select multiple items, then right-click to copy names or paths or move items to the Trash. Select a single item to rename it.

### Paste and open paths

- Copy files in Finder and press **⌘V** in a terminal to insert separately quoted paths. Pasting a screenshot inserts a temporary image path. Nomoo removes temporary images on normal quit.
- With Nomoo running, use `nomoo .` to open the current folder or `nomoo Sources/main.swift:100` to jump to line 100.

### Installation and upgrades

Install with `brew install --cask yunie9/tap/nomoo`. If you installed with Homebrew, run `brew upgrade --cask yunie9/tap/nomoo` once the updated cask is available. For this exact version, download the Apple Silicon ZIP from **Assets** and follow the [verification and installation guide](https://github.com/Yunie9/Nomoo/blob/v0.1.1/docs/Packaging.md#installing-nomoo). The app is ad-hoc signed without Apple notarization.

Save your work and finish running tasks before upgrading. Nomoo restores layouts and saved terminal output in fresh shells. Restart your programs manually. Layout templates containing Files or Activity tabs require 0.1.1 or later.

[Full changelog](https://github.com/Yunie9/Nomoo/blob/v0.1.1/CHANGELOG.md) · [User guide](https://github.com/Yunie9/Nomoo/blob/v0.1.1/docs/USAGE.md)
