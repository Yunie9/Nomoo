# Getting started with Nomoo

English · [简体中文](zh-CN/GETTING-STARTED.md) · [Documentation](README.md)

[Build and launch](../README.md#build-and-run) · [User guide](USAGE.md)

Start [Nomoo](../README.md#install) or [Nomoo Dev](../README.md#build-and-run). Both include the `nomoo` command in their terminals. The examples below use the [sample files](../demo/README.md) in the Nomoo repository.

## Set up a task

Press **⌃⌘O** and choose the Nomoo repository. This creates a **Workspace** with that folder as its root. Use **⇧⌘N** instead when a task spans several repositories and you want to leave the root unset.

Each Workspace starts with one **Desk**. A Desk is one screen of work. Split it with **⌘D** for a pane on the right or **⇧⌘D** for one below. Each pane can hold several **Tabs**. A Tab can hold a terminal, an open document, Files or Activity. Drag a Tab to an edge to split, or into the center of another pane to join its tabs.

For example, keep your coding agent and its tests on one Desk. Create a second Desk with **⇧⌘T** to review changes. Each terminal keeps its own working directory. Desks have no directory setting.

| To do this | Default shortcut |
| --- | --- |
| Create a Tab in the current pane | ⌘T |
| Move between Desks | ⌘[ or ⌘] |
| Cycle through Tabs across the Desk | ⇧⌘[ or ⇧⌘] |
| Focus the adjacent pane | ⌃⌘ and an arrow key |
| Jump to a sidebar item | Hold ⌘ to see numbers, then press 1–9 |
| Find text in terminal scrollback | ⌘F, then ⌘G or ⇧⌘G |
| Discover available commands | ⇧⌘P |

The sidebar keeps the Desk's last focused Tab, Tabs with an explicit status and Tabs with unread notifications visible. Click **+N** for the rest. A Desk with only one such visible Tab collapses by default. Open **Settings → General** to change automatic collapse or inline display.

## Inspect a result

From the repository root, run `python3 demo/report.py`. Its output includes absolute paths to the files behind the report.

- **⌘-click** `report.py:8` to inspect the calculation. Click the second reference with ⌘ held to jump to line 16 in the same Tab.
- **⇧⌘-click** a path to open the file in an external application. In a file Tab, the app icon opens the file and the arrow lets you choose a different app for that extension.
- If a path spans several lines, select just the reference and ⌘-click it. For a partial name, press **⌘P** to search or **⇧⌘E** to browse. The Files panel shows the current search location and lets you switch to the parent or Workspace folder.

Try `nomoo demo/report.py:8` in a Nomoo terminal at the repository root. To keep a file list beside the code, press **⇧⌘E**, choose **Open in Tab** and drag the new tab to a pane edge. Click a file to see its details, then press Return to open it.

Writable code and text files open in edit mode. Markdown and HTML open as previews. Use **⇧⌘M** for source, **⌃⌘E** to start or finish editing, and **⌘S** to save. HTML previews disable page scripts and external resources. If another program changes the file, you can save a separate copy.

## Send work back to the right Tab

Run these commands in a Nomoo terminal. Switch Desks during the delay.

```sh
nomoo --api 2 tab set self --status running
sleep 5
nomoo --api 2 tab set self --status waiting
nomoo --api 2 notify --kind waiting --title "Review the report" --silent
```

`self` follows the calling Tab even when you switch Desks. **⇧⌘U** jumps to an unread notification. **⇧⌘A** opens Activity, where you can find the source by title. Reading the notification leaves the `waiting` status in place. To clear it, run `nomoo --api 2 tab set self --status ""` in the original terminal.

For scripts, `nomoo here --json` returns the caller's current IDs. Use an explicit full ID when calling from outside Nomoo. If a shell startup file replaces your PATH, try `"$NOMOO_CLI_PATH" help` inside Nomoo. The CLI can also run from `Nomoo.app/Contents/Helpers/nomoo` while the app is running.

## Keep or close a session

| Action | What happens |
| --- | --- |
| Switch Desks or Workspaces | The sessions keep running. |
| Close a terminal Tab with ⌘W | Confirmation ends the session. Closing the last Tab removes its Desk. Removing the last Desk removes the Workspace without archiving it. |
| Close a Workspace with ⌃⌘W | Nomoo archives the layout. While the original window remains open, running sessions stay attached. Reopen with ⇧⌘H. |
| Quit with ⌘Q | Nomoo saves the layout and ends running sessions. Relaunch starts new shells. Previously saved output can appear above the prompt. |

Save edits before closing a window. To keep a Workspace for later, archive it first. A restart cannot resume a running process. Use your agent's own resume command if it offers one.

## Control local access

Open **Settings → General → Privacy**. Two independent options are on by default.

- **Allow CLI access to terminals** lets programs running as your macOS user read output, send input and start commands. Turning it off disables `nomoo terminal` operations. Other CLI features such as Workspace navigation and notifications remain available.
- **Save and restore terminal output** stores up to 1 MiB of recent output per terminal as unencrypted text on this Mac. Disabling it leaves existing snapshots on disk. **Clear Saved Output** removes those snapshots and preserves shell command history.

Nomoo and Nomoo Dev have [separate settings and session data](CONFIGURATION.md#data-locations). In the app you are using, edit `settings.jsonc` for general preferences, `keybindings.jsonc` for shortcuts and `ghostty.conf` for terminal options. Press **⇧⌘,** to reload all three files.

See [configuration](CONFIGURATION.md), [keyboard shortcuts](KEYBINDINGS.md) and [terminal commands](CLI-TERMINAL.md) for details. Run `nomoo help` or `nomoo help terminal` for local command help in English.
