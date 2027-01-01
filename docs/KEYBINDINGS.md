# Keyboard shortcuts

English · [简体中文](zh-CN/KEYBINDINGS.md) · [Documentation](README.md)

Press **⇧⌘P** to open the command palette. Search by action, category or shortcut. Try `split`, `split right` or `cmd+d`. Use ↑ and ↓ to select a command, Return to run it and Esc to cancel. Menus, context menus and button tooltips reflect your custom shortcuts.

## Common shortcuts

| Action | Default shortcut |
|---|---|
| Cycle through Workspaces, Desks or Tabs | ⌥⌘[ / ], ⌘[ / ], ⇧⌘[ / ]. You can also use ⌃Tab and ⇧⌃Tab for Tabs |
| Jump to a Tab or a collapsed Desk in the sidebar | ⌘1–9. Hold ⌘ to see each row's shortcut |
| Switch Workspaces by number | ⌃⌘1–9. Hold ⌃⌘ to see Workspace numbers |
| Split right or down | ⌘D, ⇧⌘D |
| Focus an adjacent pane | ⌃⌘ and an arrow key. Cycle through panes with ⌥⌘P and ⌥⇧⌘P |
| Rename a Tab, Desk or Workspace | ⇧⌘R, ⌃⌘R, ⌃⇧⌘R |
| Edit Tab information, set Tab status or send a notification | ⌘I, ⇧⌘I, ⌃⌘I |
| Close the current Tab, delete a Desk or close a Workspace and keep it in history | ⌘W, ⌥⌘W, ⌃⌘W |
| Create a Workspace from a folder, set its root or open Workspace History | ⌃⌘O, ⌃⇧⌘O, ⇧⌘H |
| Expand or collapse the current Workspace | ⌃⌘[ |
| Expand or collapse the entire current Desk | ⌃⌥⌘] |
| Show or hide regular Tabs on the current Desk | ⌃⌘] |
| Toggle the sidebar or full screen | ⌘B, ⌃⌘F |
| Open Activity or jump to a tab with unread notifications | ⇧⌘A, ⇧⌘U |
| Find in the terminal, find next or find previous | ⌘F, ⌘G, ⇧⌘G |
| Open a file, show Workspace files or show a file in Finder | ⌘O, ⇧⌘E, ⇧⌘J |
| Start or finish editing, save or go to a line | ⌃⌘E, ⌘S, ⌘L |
| Switch between preview and source, show the Markdown outline or format code | ⇧⌘M, ⇧⌘O, ⌥⌘L |
| Open in an external app or choose an app | ⌥⌘O, ⌥⇧⌘O |

In **Activity**, press Tab to switch between notifications and statuses. Use ⌘F to focus search, ⌘U to toggle **Unread only**, ⌘R to mark the selection as read, ⇧⌘R to mark all as read and ⌘I to edit a status. Press ⌘⌫ to remove the selected notification or clear the selected status. Press ⇧⌘⌫ to clear read notifications. When the search field contains text, deletion shortcuts edit the query first.

## Change and reload shortcuts

Press **⌥⌘,** to open shortcut settings. You can also edit [`keybindings.jsonc`](CONFIGURATION.md#data-locations) and press **⇧⌘,** to reload it. See the [configuration reference](CONFIGURATION.md#shortcuts) for examples of groups and two-step shortcuts.

While Nomoo is running, manage shortcuts in **Settings → Shortcuts** or with `nomoo keybinding`. Both use the same validation and save logic. After a successful write, menus, shortcut hints and the editor update together. The command leaves Ghostty, VS Code and system shortcuts unchanged.

```sh
nomoo keybinding list
nomoo keybinding list --scope activity
nomoo keybinding get splitRight --json
nomoo keybinding check splitRight alt+cmd+r --field available
nomoo keybinding set splitRight alt+cmd+r
nomoo keybinding reset splitRight
```

Use the `id` from the list to identify an action. The modifiers are `ctrl`, `alt`, `shift` and `cmd`. Nomoo normalizes capitalization and modifier order. Only `quickFile` accepts a double tap of Shift, written as `double-shift`. Monaco commands also accept two key combinations separated by a space. Quote the pair when passing it to the CLI.

Sidebar navigation keeps the IDs `desk1` through `desk9` in the configuration file and CLI, so existing custom bindings still work. These IDs map to the first nine targets down the current window's sidebar. The defaults are ⌘1–9. Each listed Tab and each collapsed Desk takes one slot. A Desk with an inline Tab counts once. Hold the corresponding modifiers to see the current bindings. The IDs `workspace1` through `workspace9` still follow Workspace order and default to ⌃⌘1–9.

| Scope | Actions | Storage |
|---|---|---|
| `app` | App, Workspace, Desk, pane, Tab, general editing and file actions | `keybindings.jsonc` |
| `activity` | Actions in the [Activity window](NOTIFICATIONS.md). You can reuse Workspace shortcuts. Reserve the shortcuts for closing, quitting, opening Activity and jumping to unread notifications | `keybindings.jsonc` |
| `editor` | Nomoo's `nomoo.*` editing commands and supported Monaco shortcut overrides | `editor` and `editor.rules` in `keybindings.jsonc` |

```sh
nomoo keybinding get undo --scope editor
nomoo keybinding set editor.action.commentLine 'cmd+k cmd+c'
nomoo keybinding reset editor.action.commentLine
nomoo keybinding set activitySearch ''
nomoo keybinding reset activitySearch
```

- Every command accepts `--scope`. The IDs `undo` and `redo` exist in both the app and the editor. They default to the app commands. Use `--scope editor` for an editor-only override. In Settings, **Edit and View** contains app undo and redo, and **Editor · Common** contains their Monaco equivalents.
- Nomoo manages actions with a `defaultKey`. Pass an empty string to unbind one or use `reset ID` to restore its default. Monaco entries have `overrides`. The `key` field shows the last explicit override, with an empty string indicating the editor's built-in behavior. Setting a shortcut replaces existing overrides for that command. Both an empty string and a reset remove the overrides.
- Use `check KEY` to see whether a shortcut is taken. Use `check ID KEY` to test it for a specific action, which can keep its own binding. Neither check writes to the configuration. In scripts, use `--field available` for a Boolean or `--json` to inspect `data.conflicts`. A check can succeed while reporting a conflict. A conflicting write fails and leaves the original configuration intact.
- Checks cover shortcuts managed by Nomoo and explicit editor overrides. They cannot enumerate every shortcut built into macOS, other apps, terminal programs or Monaco. Custom shortcuts can override built-in editor behavior.
- If an edit is in progress in Settings, finish it before retrying the write. If the configuration has changed on disk, reload it from the menu first. Saving serializes the configuration again, so keep a backup when making advanced edits.

## Conflicts and focus

Nomoo keeps its own shortcuts. To reuse a familiar binding from another editor, find the supported action with `nomoo keybinding list --scope editor` and bind it in Nomoo. Extension keymaps and commands from other editors are not loaded. Use the app scope for file navigation and Desk shortcuts.

- `cmd+k cmd+c` and `cmd+k cmd+y` can share their first step. Binding `cmd+k` alone to another command in the same context creates a conflict. The second step of `cmd+k cmd+c` can share ⌘C only while it remains assigned to Copy. By default, increasing the font size uses both ⌘= and ⇧⌘=. Rebinding the action releases the alias.
- When you edit the search field in Activity, it gets first use of Cut, Copy, Paste, Select All, Undo and Redo. When the field contains text, deletion shortcuts edit the query first. You can still use the buttons to remove notifications or clear statuses.
- Save, preview and go-to-line actions apply to the document in the current window. When Settings, Activity or another auxiliary window is in front, closing it leaves the Tab behind it open.
- **Reload Config** (⇧⌘, by default) reads `settings.jsonc`, `ghostty.conf` and `keybindings.jsonc` together. Nomoo keeps the current configuration if a file is missing, parsing fails or shortcuts conflict. Fix the files and reload again. Settings preserves unsaved formatting rules. Check for external changes before saving them.

## Find, files and windows

The table lists default shortcuts and their settings IDs. **Edit → Find** follows focus. It searches terminal scrollback, opens Monaco's Find widget in the source editor or opens system Find in supported native text controls. Activity has its own `activitySearch` binding.

| Default shortcut | Action | Settings ID |
|---|---|---|
| ⌘F | Find | `find` |
| ⌘G / ⇧⌘G | Find Next / Find Previous | `findNext` / `findPrevious` |
| ⌃⌘E / ⌘S | Edit or Finish Editing / Save | `toggleEditing` / `save` |
| ⌘L / ⇧⌘M / ⇧⌘O | Go to Line / Toggle Preview / Markdown Outline | `panelLine` / `preview` / `outline` |
| ⌥⌘O / ⇧⌥⌘O | Open in External App / Open With… | `openExternal` / `chooseExternal` |
| ⇧⌘J | Show in Finder | `revealFile` |
| ⌘W / ⇧⌘W | Close the focused item / Close Tool Panel | `closeFocusedItem` / `closeTools` |
| ⌃⌘F / ⌥⌘H | Toggle Full Screen / Hide Others | `toggleFullScreen` / `hideOthers` |
| ⇧⌘/ | Nomoo User Guide | `userGuide` |

- In terminal search, ↩ and ⇧↩ also move between matches. Esc closes search and returns focus to the terminal. During text composition, the input method handles candidate selection first. Switching away from the terminal hides its search bar.
- In Files, ⇧⌘G defaults to **Go to Folder…**. The current context determines whether `filesFolder` or `findPrevious` runs, so they can share this shortcut.
- In the file toolbar, the app icon runs `openExternal` and the dropdown arrow runs `chooseExternal`. Both actions remain available in Quick Look and when a file fails to load. Save, preview and edit are enabled when the document supports them.
- ⌘W closes the current Tab in the main window or the current auxiliary window. To close an entire window directly, assign a separate shortcut to **Window → Close Window** (`closeWindow`). Hide Nomoo (⌘H) and Minimize (⌘M) keep their system menu shortcuts.

## Shortcut hints

The file browser, Quick Open, Recent Files, command palette and Activity window show available actions along the bottom. In Workspace History, use ↑ and ↓ to select a Workspace, Return to reopen it and Esc to close the window. Reopening is disabled in read-only mode. The editor toolbar becomes more compact in narrow panes. Hover to see the full shortcuts. Buttons in the terminal close and app quit dialogs show the current bindings.

With sidebar shortcut hints enabled, hold ⌘ to see navigation numbers and the Settings shortcut, ⇧⌘ to see Activity and Workspace History shortcuts, or ⌃⌘ to see Workspace numbers. Custom shortcuts change which modifiers reveal these hints.

### File references in the terminal

Drag one or more local files from Finder into a terminal. Nomoo quotes each path separately and waits for you to press ↩ to submit it. It rejects remote URLs and paths containing newlines or control characters.

⌘-click a path to open the file. Hold ⇧ as well to switch between opening it inline and in an external app. For a path that wraps across lines, select the whole reference and ⌘-click the selection or open the file reference from the context menu. Nomoo can strip common TUI vertical bars, line breaks and Markdown link syntax from a selection.

If Nomoo cannot find the file, ⌘-clicking a filename with an extension or a path starts Quick Open, even for common line-wrapped references. You can do this without selecting text first. If Nomoo misidentifies the boundaries, select the reference manually and try again, or select it and press the Quick Open shortcut (⌘P by default). The search field retains the filename and line number, as in `Sample.swift#L138`. For files with the same name, Nomoo favors results with the longest matching sequence of trailing path components. Select a result and press ↩ to open it, or Esc to cancel. You can edit or remove the line number in the query. Hovering never starts a directory search.

### Files panel

Quick Open File (⌘P or double-tap Shift) focuses search, Browse files (⇧⌘E) focuses the directory tree and Recent Files (⌘E) shows your history. If a terminal reference fails to resolve, the panel fills in the filename and line number. In directory mode, type a query to switch to a results list. Clear it to return to the tree for the current scope. The scope menu offers the parent folder, current directory, project or Workspace directory. Duplicate paths appear once.

- In the tree, search results or recent files, ⌘-click individual items or ⇧-click a range. Right-click the selection to copy names or full paths (one per line), or move items to the Trash. Select a single item to rename it.
- With the list focused, ⌥⌘C copies paths and ⌘⌫ asks for confirmation before moving items to the Trash. Selecting a folder and its contents moves the folder once. Close files open in Nomoo before renaming or moving them or their enclosing folders.
- Use ↑ and ↓ or click once to see file or folder details. If the input method is showing candidates in the search field, it handles the keys first.
- Press ↩ or double-click to open the selected file. Press ⌘↩ to open it externally.
- Use the button beside the search field to toggle file details. Below 600 pt, the panel hides the details and the button. Widening it restores your preference.
- Press Esc, use the close shortcut or click outside to dismiss the floating panel. A Files tab stays open when you click elsewhere. Close it with ⌘W. A separate file editor still asks you to confirm what to do with unsaved changes.

#### Navigation in Files

| Default shortcut | Action | Settings ID |
|---|---|---|
| ⌘↑ | Move the search scope to the parent folder | filesParent |
| ⌘↓ | Enter the selected folder or open the selected file | filesEnter |
| ⇧⌘G | Enter a folder path, including relative paths and `~/` | filesFolder |
| ⌘R | Refresh the directory or rescan | filesRefresh |
| ⌘↩ | Open in an external app | filesExternal |
| ⌥⌘J | Clear the query, expand the file tree and select the file | filesReveal |

You can change these bindings in shortcut settings. Press ⌘P in the panel to return to search. Choose a folder from the scope menu. Switching scopes preserves the query and line number. If the current Tab contains a file when you start browsing, the panel tries to locate it in the project tree. **Show in Finder** still opens Finder.

**All Workspace Projects** derives a list of projects from terminal directories in the current Workspace. It uses file directories when no terminal has a usable directory. The option appears when there are at least two distinct projects. Clearing the query in this mode keeps the flat list. Choose a specific directory to return to the tree. Recent Files uses the existing file access history.

Search matches filenames and relative paths. In **All Workspace Projects**, the relative path includes the project name. You can also use `./` or an absolute path. Try `.env`, `.gitignore` or `.github/workflows` to find dotfiles or files in hidden folders.

Search collects up to 20,000 files across all projects combined. Scans skip version control metadata directories such as `.git`, packages, symbolic links and common dependency, cache and build directories. When searching your home directory, `/Users`, `/`, `/tmp` or `/private/tmp`, Nomoo scans only the top level. **Partial results** appears when a scan reaches the limit, has a restricted scope or skips build directories. If nothing matches, broaden the scope or choose a folder. Nomoo stores the window size, split ratio, file details setting and six most recent directories locally in its preferences domain. Workspace snapshots exclude these settings.
