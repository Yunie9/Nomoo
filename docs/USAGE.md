# Nomoo user guide

English · [简体中文](zh-CN/USAGE.md)

[Documentation](README.md) · [Build and install](Packaging.md) · [Keyboard shortcuts](KEYBINDINGS.md) · [Configuration](CONFIGURATION.md) · [CLI reference](CLI.md)

## Start with one task

Open **Help → Nomoo User Guide** in the app for an offline reference. It shows your current shortcuts. The examples below use the defaults.

Suppose you're working with a coding agent and want to run tests while reviewing the files it changes. Open Nomoo and try the following in a single Workspace.

1. Press **⌃⌘O** to choose your project folder, then run your usual agent command. You can also press **⇧⌘N** to create a Workspace without a folder.
2. Press **⌘D** to split the pane to the right and run tests in the new terminal. Use **⇧⌘D** to stack the panes vertically.
3. **⌘-click** a file path in the test output to see the failing line in Nomoo. Hold **⇧** as well to open it in an external app.
4. Press **⇧⌘T** to create a Desk for another part of the same task. Use **⌘[** and **⌘]** to switch back. The original terminals and tasks keep running.

To try an example, open the Nomoo source directory and run `python3 demo/report.py`. In the output, ⌘-click `report.py:8` and then `report.py:16`. Each click takes you to a different line in the same tab.

[Workspaces and splits](#workspaces-and-splits) · [Opening files and links](#opening-files-and-links) · [Editing and saving](#editing-and-saving) · [Notifications and automation](#notifications-and-automation) · [Closing and restoring](#closing-archiving-and-restoring) · [Privacy](#local-privacy)

## Workspaces and splits

| Object | Purpose | Default shortcuts |
|---|---|---|
| Workspace | Groups related work for a project or task, with an optional root folder | ⇧⌘N to create, ⌃⌘1–9 to switch |
| Desk | Remembers the split layout and focus for one screen of work, independent of any folder | ⇧⌘T to create, ⌘[ / ⌘] to switch |
| Tab | Holds a terminal, a file, Files or Activity | ⌘T for a new terminal, ⇧⌘[ / ⇧⌘] to cycle across panes |
| Pane | A display area shared by the tabs it contains | ⌃⌘ with an arrow key to move focus |

Press **⌘N** for a new window or **⌘B** to show or hide the sidebar. Use **⇧⌘P** to search commands and **⌥⌘,** to customize shortcuts. Menus and button hints reflect your changes. Press **⌘,** to open Settings. Under **General → Language**, choose Simplified Chinese, English or System Default.

A Workspace can include multiple folders. Right-click the Workspace to set, change or remove its [root folder](WORKSPACE-ROOT.md). The first terminal in a new Desk starts in the fixed Workspace root when available. Existing terminals keep their current directories.

### Move windows and tabs

Drag empty space at the top to move the window. When you drag a tab, a line or highlighted region shows where it will land. Press Esc to cancel.

| Drop target in the same window | Result |
| --- | --- |
| Insertion line on a tab bar | Reorder or insert into another pane. Hold near either end to scroll |
| Pane edge or center of another pane | Split at the edge or join the existing pane in the center |
| Sidebar tab | Join that tab’s pane |
| Desk or Workspace title | Join the last focused pane of the Desk. A Workspace uses its last selected Desk |
| Empty space below the sidebar list | Create a Desk at the end of the original Workspace. At least one tab must remain in the original Desk |

Moving a tab preserves its terminal session. Moving out the last tab removes the empty Desk and any empty Workspace without archiving them.

Tab widths follow their titles. When the tabs no longer fit, scroll horizontally or click the down arrow to list every tab in that pane. The checkmark identifies the selected tab. Selecting a tab brings it into view.

In a narrow pane, hover over the tab bar and click **…** to split the pane or add a tab. Hover over a truncated title to read its full name.

### Keep Files or Activity open as a tab

**⇧⌘E** and **⇧⌘A** still open nonmodal windows. Click **Open in Tab** beside the Files search field or at the top left of Activity to bring the current query into your Desk. Drag the tool tab beside a terminal to split the pane. Opening a file or jumping to a notification leaves the tool tab available. Press **⌘W** to close the focused tab.

Files uses the current browsing folder for directory inheritance and layout export. Restarting restores tool tabs and the Files browsing directory. Workspace snapshots omit searches, filters and notification records.

### Navigating the sidebar

Click a Workspace or Desk to select it and restore its layout. Double-click to also expand or collapse its contents. Click a tab to jump to its pane. Use disclosure arrows or the regular-tab count to show or hide rows without switching away from your current task. Double-click the empty space below the list to create a Desk in the last Workspace.

Drag Workspaces or Desks to reorder them. Drag a Desk to another Workspace title to append it, or to a Desk there to choose its position. Its split layout, focused tab and sessions move with it. Moving the last Desk removes the empty Workspace. Drop on the upper half of a heading to insert before the group, or on its lower half or a child row to insert after it. The insertion line shows where the group will land. Drag empty space at the top of the window to move it. Drag the sidebar's right edge to resize it or double-click the edge to restore automatic sizing.

A Desk's **always-visible tabs** include the last focused tab, any tab with an explicit status (including Idle) and any tab with unread notifications. Each tab counts once. All others are **regular tabs**.

- **Expanding a Desk** lists only its always-visible tabs. If there are regular tabs, click `+N` beside the title to reveal them and `−N` to hide them. Collapsing and reopening the Desk returns to the always-visible tabs.
- **With one always-visible tab**, a Desk collapses automatically by default. The tab's title, status and unread dot appear next to the Desk name. If the titles match, the name appears once and you can still change each status separately. The Desk takes up one row even if it contains several regular tabs. The pencil and close buttons act on the Desk. Right-click the row and open the **Tab** submenu to rename the tab, set its status or close it.

Hover over a Desk and click the arrow on its left to expand or collapse it manually. Use **⌃⌥⌘]** for the current Desk. If there are regular tabs, press **⌃⌘]** to toggle them or expand a collapsed Desk with all tabs visible. A Desk you expand manually stays open when the sidebar refreshes. When a second always-visible tab appears, an automatically collapsed Desk expands. A Desk you collapsed manually stays closed.

You can control automatic collapsing and inline display independently under **Settings → General**. In `settings.jsonc`, the corresponding settings are `sidebar.autoCollapseSingleVisibleTab` and `sidebar.inlineSingleVisibleTab`. Both default to `true`.

Hold **⌘** to see sidebar numbers. Each listed tab in an expanded Desk gets a number, and a collapsed Desk gets one number. Hidden items take no numbers. For example, if the first Desk lists two tabs and the second Desk is collapsed, **⌘3** takes you to the second Desk.

Double-click a selected tab to rename it. Right-click a Workspace or Desk to rename it or restore [automatic titles](WORKSPACE-ROOT.md#automatic-titles). Terminal tabs use the title reported by the running program or the folder name if the program hasn't supplied one. Clear a custom title to resume automatic naming.

### Managing Workspaces with the mouse

| Location | Action |
|---|---|
| Workspace or Desk in the sidebar | Hover and click ＋ to add a Desk to that Workspace or a tab to that Desk. Click the pencil to rename or × to close. |
| Any sidebar row | Click the icon to choose a preset status, set a custom one or clear it. Right-click the title to copy the full ID. |
| Tab in the sidebar or main area | Right-click the title to create a tab in the same pane, split right or down, set a status, send a notification, mark it as read or copy the full ID. For inline tabs, use the Tab submenu. |
| Bottom of the sidebar | Open Activity, Workspace History or Settings. |

## Opening files and links

Hold **⌘** and hover over a path or link in terminal output. An underline marks targets you can open. **⌘-click** to open a file in the current Desk or **⇧⌘-click** to open it directly in an external app. Web links open in your browser or through a configured command.

To swap the two file gestures, open **Settings → General → Files** and enable **Open files externally on ⌘ Click**. The in-app guide follows this setting.

- If the file is already open in this Desk, Nomoo takes you to its tab. New files open in a pane on the right by default. Nomoo reuses an existing right pane when available.
- Supported references include `Sources/TerminalView.swift:128:4`, `Sources/TerminalView.swift#L128-L135` and `Sources/TerminalView.swift(128,4)`. For a range, Nomoo jumps to the first line. Relative paths resolve from the current terminal or file directory.
- For a path that wraps across lines, try clicking it first. If Nomoo picks up the wrong span, select the full reference and ⌘-click or right-click to open it. If Nomoo recognizes only a filename and extension, it starts a search with that filename.
- To open a file or folder from Finder, use **Open With**. The **Services** menu also lets you choose **Open in Nomoo** or **Open in Nomoo Dev**.

### Pasting files and screenshots into a terminal

Copy files or folders in Finder and press **⌘V** in a terminal, or drag them into it. Nomoo inserts each original path as a separate quoted shell argument. Press Return to submit. Paths containing line breaks or control characters are rejected.

File references take priority over text, followed by image data. Plain text stays unchanged and multiline text requires confirmation. For a screenshot or copied image, Nomoo inserts the path to a private temporary file. PNG and JPEG keep their format. TIFF becomes PNG. For images over 128 MiB or 32 megapixels, save the image and copy the file from Finder instead.

Temporary images are removed when Nomoo quits normally. Save a separate copy if you need the image later.

### Search and file details

Press **⌘P** or tap Shift twice to search, **⇧⌘E** to browse folders or **⌘O** to open the system file picker. The Files panel follows the current tab. You can move up one folder or switch to the Workspace folder. Click an item or use the arrow keys to see its type, size, dates and path when available. Selection leaves file contents unopened. Below 600 pt, the list fills the panel. Press Return or double-click to open it in the main window, or use **⌘↩** to open it externally. See [Files panel and search rules](KEYBINDINGS.md#files-panel).

Search for `.env` or `gitignore` to find dotfiles, or enter `.github/workflows` to find files in a hidden directory.

Hold ⌘ or ⇧ to select multiple items. Right-click to copy names or paths, or move the selection to the Trash. Select one file or folder to rename it from the same menu.

Use **⌘E** for recent files, **⇧⌘⌫** to return to your last edit and **⌥⌘← / ⌥⌘→** to navigate back or forward. In a terminal, press **⌘F** to search scrollback, **⌘G / ⇧⌘G** to move between matches and Esc to return to the terminal.

Click the app icon in the file toolbar to open the original file in that app. Click the adjacent ▾ to choose an app or select **Other…** to browse for one. After a successful open, Nomoo remembers the app by file extension or, for files without an extension, by filename. Choose **System Default** to follow macOS again. Your system file associations stay unchanged. If you have unsaved changes, you can save before opening or keep the draft and open the version on disk.

To always open a file type with a particular command, add an [external open command](CONFIGURATION.md#external-open-commands) under **Settings → General**. A matching command takes precedence over a remembered app.

## Editing and saving

| File | Default view | Common actions |
|---|---|---|
| Writable code and plain text | Source editor | ⌘F to find, ⌘L to go to a line, ⌘S to save |
| Markdown | Rendered preview | ⇧⌘O to jump to a heading, ⌃⌘E to edit rich text, ⇧⌘M to toggle source |
| HTML | Static preview | ⌃⌘E to edit source, ⇧⌘M to preview the draft |
| Other supported documents | Read-only preview | Click the app icon to continue in an external app. |

Opening Markdown or HTML at a specific line takes you directly to the source. HTML previews block page scripts, external files and network resources. Use source editing for Markdown when you need to preserve whitespace and the original formatting.

In the source editor, press **⌥⌘L** to format the selection or the whole file. Nomoo includes formatters for JSON, HTML and CSS. Configure external commands for other languages under **Settings → Editor**. You can undo formatting.

Unsaved drafts stay in place when you switch tabs, Desks or preview modes. When closing a file, you can save, cancel or discard changes. Switching modes or unloading the editor may reset undo history. When Nomoo detects an external change, it blocks the overwrite and keeps your draft. You can save a copy, and subsequent saves will go to that copy. Avoid saving the same file in two editors at once. Another program can write between the last check and the replacement.

## Notifications and automation

A **status** describes the current state. A **notification** records an event. Click a sidebar icon to set a status. Press **⇧⌘A** to open Activity or **⇧⌘U** to return to the source of an unread notification. Reading the notification leaves the status in place.

Run these commands in a Nomoo terminal, then switch to another Desk. After five seconds, the original tab gets an unread marker and your input focus stays where it is.

```sh
nomoo --api 2 tab set self --status running
sleep 5
nomoo --api 2 tab set self --status waiting
nomoo --api 2 notify --kind waiting --title "Please check the output" --silent
```

The `--silent` flag keeps the notification inside Nomoo. Back in the original tab, run `nomoo --api 2 tab set self --status ""` to clear the status. In-app notifications work even when macOS banner permission is off.

Run `nomoo here --json` to see the caller's identity and `nomoo help` to list commands. Scripts can use `"$NOMOO_CLI_PATH"` to run the version bundled with the app. See [notifications and status](NOTIFICATIONS.md), [caller context](CLI-CORE.md), [split templates](CLI-LAYOUT.md) and [terminal input and output](CLI-TERMINAL.md).

## Closing, archiving and restoring

**To put running tasks aside temporarily, press ⌃⌘W to archive the Workspace and keep its original window open.**

| Action | Effect on sessions |
|---|---|
| Switch Desks or Workspaces | Background terminals keep running. |
| ⌘W to close a tab | Nomoo prompts you to save unsaved file changes. For a terminal, press ⌘W again to confirm and end the session. |
| ⌥⌘W to delete a Desk | Closes all its tabs and ends their terminal sessions. |
| ⌃⌘W to close a Workspace | Archives the layout. Running terminals and file drafts stay in memory while the original window remains open. Press ⇧⌘H to reopen the Workspace or delete it permanently. |
| Close a window directly | Ends the sessions in that window. Archive any Workspaces you want to keep first. |
| ⌘Q to quit | After confirmation, Nomoo saves layouts and ends sessions. At the next launch, it restores Workspaces, panes, focus and directories, then starts fresh shells without rerunning old commands. |

**Closing the last tab** removes the empty Desk. Removing the last Desk also deletes the Workspace without adding it to history. To keep the layout, archive the entire Workspace before closing its last tab.

In Workspace History, **Running** means at least one terminal is still active. **In memory** means the original window still holds the Workspace with no terminals running. **Saved** means the Workspace must be restored from disk. Permanently deleting an archive ends any remaining sessions and removes the layout and history. Source files on disk stay intact.

### Command history and output

If you use zsh with history saving enabled, Nomoo first loads the history specified by your shell configuration, then switches to a separate history for the current tab. After restarting, use ↑ or Ctrl+R to recall commands. Archiving keeps the history. Destroying a tab removes its history. `SAVEHIST` limits the number of entries, and tools that read `HISTFILE` see the tab-specific path. Other shells use their own history settings.

By default, you can scroll back through up to 1 MiB of recent output per terminal after restarting. If a TUI returns to the normal screen and prints a resume command on exit, that hint may appear in scrollback too. To continue a task, use the original program's resume command.

### Running tasks and save failures

You can adjust **Gracefully stop terminal jobs** under **Settings → General**. By default, Nomoo sends Ctrl+C to foreground jobs it can identify, then attempts to terminate any that are still running. After a timeout, you can keep waiting, keep the remaining sessions running or force them to end. Whether a third-party program saves its progress depends on how it handles shutdown.

**If saving fails during quit**, Nomoo stays open by default. Fix disk permissions or free up space, then click **Retry**. Retrying repeats only the save and sends no further Ctrl+C. **Quit Anyway** may lose recent changes. If a task has already stopped, canceling the quit keeps the window and scrollback available but cannot restart the task.

**After an unexpected interruption**, Nomoo can restore only the most recently saved layout and terminal output. Output produced after archiving, changes still waiting to be written to disk and in-memory file drafts may be lost. Nomoo starts new shells after a restart and leaves it to you to relaunch earlier TUIs.

## Local privacy

By default, **other programs running under the same macOS user account can use the CLI to read terminals and send input**. Saved output may contain command arguments, environment variables or other sensitive information.

Under **Settings → General → Privacy**, you can turn off CLI terminal access and output saving independently. You can also edit the `privacy` group in [`settings.jsonc`](CONFIGURATION.md#data-locations) and reload the settings. Both options are on by default. Resetting General settings preserves your privacy choices.

| Setting | Effect |
|---|---|
| `allowTerminalCLI` | Turning this off disables reading, sending input and keystrokes, waiting and launching processes through `nomoo terminal`. Workspace operations, layout, status and notifications remain available. |
| `saveTerminalOutput` | Stores up to 1 MiB of unencrypted text per terminal on this Mac. Snapshots can include terminal color and style codes. Turning it off stops writing and restoring snapshots. Existing snapshots stay on disk. |
| Clear Saved Output… | After confirmation, deletes locally saved terminal output, including output from archived Workspaces. Live screens, scrollback and zsh command history stay intact. If saving is on, archiving or quitting creates new snapshots. |

Before backing up or removing files, check [which directories belong to each app](CONFIGURATION.md#data-locations). Saved output may contain sensitive data. See [upgrading, rolling back and uninstalling](Packaging.md#upgrading-rolling-back-and-uninstalling).
