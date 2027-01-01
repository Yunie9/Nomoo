# IDs and caller context

English · [简体中文](zh-CN/CLI-CORE.md) · [Documentation](README.md)

[CLI reference](CLI.md) · [Splits and layouts](CLI-LAYOUT.md) · [Terminal operations](CLI-TERMINAL.md)

Run these commands in a Nomoo terminal. The first shows the terminal's Tab, pane, Desk, Workspace, and window. The second prints just the Desk ID.

```sh
nomoo here --json
nomoo here --field deskId
```

## Choosing a target

| Target | When to use it |
|---|---|
| `self` | Resolve the target relative to the calling terminal. For example, `nomoo desk set self --title Review` renames the Desk that **currently contains** that terminal. A background script follows its original Tab even if you switch to another Desk. |
| `focused` | Query the Tab that currently has keyboard focus or one of its parents, as in `nomoo tab get focused --json`. The query can fail if focus is elsewhere, such as in the Settings window. |
| Full ID | Use this in scripts and when working across terminals. Pass the `id` or a related ID field from a command's output, as in `nomoo tab get "$tab" --json`. |
| Short ID | When typing a `get` or `focus` command by hand, you can use `shortId`. It includes the type prefix and at least 6 more characters. As you add objects of the same type, a unique prefix may need to be longer. |
| Bare UUID | Supported for compatibility with older scripts. Use full IDs with type prefixes in new scripts. |

`nomoo tab current` follows the caller. `nomoo tab get focused` follows keyboard focus. When calling Nomoo from another app, you usually have no `self` context. Find the object with `nomoo tree --json`, then pass its full ID explicitly. One exception is `workspace root`. If you omit the target and `NOMOO_TAB_ID` is unset, it tries to query the Workspace that currently has focus.

`self` checks the instance, Tab, and session IDs supplied by the caller. Missing caller context returns `NO_CONTEXT`, a target that no longer exists returns `TARGET_GONE`, and a short ID with multiple matches returns `AMBIGUOUS`. Never fall back to the focused Tab when a target disappears. You could send input to the wrong terminal.

## Object hierarchy and screen layout

A Workspace contains Desks. Each Desk holds one screen of content, and each Tab appears exactly once. A Desk's layout consists of splits and panes. A pane can hold multiple Tabs and displays one at a time.

`nomoo tree --json` returns an ordered array of objects. Every object has a `type`, `id`, `shortId`, `instanceId`, and `windowId`. A full ID is case-sensitive and consists of a type prefix followed by 22 characters. Scripts should use the ID exactly as returned.

| Type | Prefix | Common fields |
|---|---|---|
| `window` | `win_` | `children` lists Workspace IDs. `selectedWorkspaceId` and `focusedTabId` record the window's selection. `focused` indicates whether this is the active window. |
| `workspace` | `ws_` | `children` lists Desk IDs. `selectedDeskId` identifies the selected Desk. `rootDirectory` is the absolute path you explicitly assigned or `null`. |
| `desk` | `desk_` | `workspaceId`, `focusedTabId`, `children` (Tab IDs in layout order), and `layoutRootId` (a pane or split ID). |
| `split` | `split_` | `axis`, `ratio`, and `children`. Each of the two children points to a pane or another split. |
| `pane` | `pane_` | `children` lists the pane's Tab IDs. `selectedTabId` identifies the Tab selected in that pane. |
| `tab` | `tab_` | `workspaceId`, `deskId`, `paneId`, `kind` (`terminal`, `file`, `files` or `activity`), and, where applicable, `sessionId` and `path`. |
| `session` | `ses_` | `tabId` points to the terminal Tab that owns this session. Restarting the terminal in the same Tab creates a new session ID. |

To group Tabs by Desk, read each Desk's `children`. To reconstruct the screen layout, start at `layoutRootId` and follow the tree, reading the Tab order when you reach each pane. To reuse a layout, use [`layout export` and `layout apply`](CLI-LAYOUT.md).

### Selection, visibility, and focus

In a two-column layout, two Tabs can have `visible` set to true at the same time. Each pane retains its own `selectedTabId` even when its Desk is hidden. Choose the field that matches what your script needs to know.

- `selected` indicates whether the Tab is selected in its own pane.
- `visible` indicates whether the Tab is on display in the window's current Workspace and Desk. This value stays the same if another app covers the window.
- `focused` indicates whether the Tab's terminal, file or tool view is receiving keyboard input. A Desk retains its `focusedTabId` after you switch away.
- `loaded` indicates whether Nomoo has created the terminal, file or tool view. `unread` indicates unread activity. Listing Tabs never starts an unloaded terminal.

`here` returns the calling Tab's object with an additional `tabId` field equal to `id`. Single-object queries such as `here`, `tab get`, and `session get` can include the `cwd` reported by the terminal. Bulk queries skip directory collection. Optional fields may be absent. For example, a file Tab has no `sessionId`.

## Environment variables at launch

Nomoo sets these variables for child processes when it starts a terminal. Existing processes keep their original values when you move a Tab or change the Workspace directory.

| Variable | Meaning |
|---|---|
| `NOMOO_PROFILE` | `dev` for Nomoo Dev or `release` for Nomoo. Reports the launching app's [data location](CONFIGURATION.md#data-locations). Setting this variable does not switch apps. |
| `NOMOO_INSTANCE_ID` | The current Nomoo process's `app_` ID. It changes when the app restarts. |
| `NOMOO_WINDOW_ID`, `NOMOO_WORKSPACE_ID`, `NOMOO_DESK_ID` | The window, Workspace, and Desk that contained the terminal at launch. |
| `NOMOO_WORKSPACE_ROOT` | The Workspace root explicitly assigned at launch. Unset if no root was assigned. |
| `NOMOO_LAYOUT_PANE_ID` | The layout pane that contained the terminal at launch. |
| `NOMOO_TAB_ID`, `NOMOO_SESSION_ID` | The Tab and the current terminal session. |
| `NOMOO_PANE_ID` | The **Tab's bare UUID**, retained for compatibility. For the layout pane, use `paneId`. |
| `NOMOO_CLI_PATH` | The absolute path to the bundled CLI, when available. |
| `NOMOO_SOCKET_PATH` | Internal connection details the bundled CLI uses to select an app instance. For automation, call the CLI directly. |

Suppose you move a terminal from Desk A to Desk B. `$NOMOO_DESK_ID` still points to A, while `nomoo here --field deskId` returns B. Use the following queries in scripts that should follow the Tab as it moves.

```sh
nomoo --api 2 desk get self --field id
nomoo --api 2 pane get self --field id
nomoo --api 2 workspace get self --field rootDirectory
nomoo --api 2 workspace root self --explain
```

The third command returns the explicitly assigned root. The fourth shows how Nomoo resolves the directory, including any automatic inference. See [Workspace folders and automatic titles](WORKSPACE-ROOT.md).

Moving or renaming a Tab preserves both its ID and its existing session ID. After you archive a Workspace, find it with `workspace history`. Reopening it may reuse sessions still in memory. Restoring from disk assigns new Tab IDs and creates new sessions when terminals start. Query the targets again after a restore. When writing to a running terminal, use `--if-session` to require a specific session and `--if-foreground` to require a specific foreground process.

## Titles, status, and metadata

Workspaces, Desks, and Tabs each have a `title`, an optional `status`, and `metadata`. Titles and statuses can repeat, so they cannot uniquely identify objects. `--title` accepts up to 200 characters and `--status` up to 40. Both reject control characters. `--auto-title` restores the automatic title, and `--status ""` clears the status.

```sh
nomoo --api 2 tab set self --meta task=build --meta branch=main
nomoo --api 2 tab get self --field metadata.task
nomoo --api 2 tab set self --unset-meta task --unset-meta branch
```

Metadata is a flat map of string keys to string values. Each object can hold up to 8 pairs, with a combined limit of 2048 UTF-8 bytes across all keys and values. Keys must start with a lowercase English letter and can contain up to 32 characters in total. Subsequent characters may be lowercase English letters, digits, underscores, periods, or hyphens. Values can contain up to 256 UTF-8 bytes and must be free of control characters. A single command cannot set the same key twice or both set and remove it.

`--field` uses periods to separate path components. If a key contains a period, use `--json` to read the full object, then look up the exact key. Other local programs running as the same user can read metadata. Keep secrets out of it.
