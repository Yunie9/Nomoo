# Nomoo CLI reference

English · [简体中文](zh-CN/CLI.md)

[Documentation](README.md) · [IDs and caller context](CLI-CORE.md) · [Splits and layouts](CLI-LAYOUT.md) · [Terminal operations](CLI-TERMINAL.md) · [Notifications and status](NOTIFICATIONS.md) · [Keyboard shortcuts](KEYBINDINGS.md)

Open a terminal in Nomoo to use `nomoo`. If your shell startup files reset `PATH`, run `"$NOMOO_CLI_PATH" help`. From another app, use `Nomoo.app/Contents/Helpers/nomoo`. Start Nomoo before trying to control windows or sessions.

**Running both builds.** Each bundled `nomoo` defaults to its own app and refuses to inherit a connection from the other build. A standalone SwiftPM build targets Nomoo Dev. Use `"$NOMOO_CLI_PATH"` for the current terminal's instance.

**Nomoo Dev** shows `DEV` at the top of the sidebar. Its extra command `nomoo-dev` preserves the current Tab inside Dev. Invoked from a release terminal, it discards the release connection and Tab IDs and addresses the primary Dev instance. Use an explicit Dev ID instead of `self` there. Start Dev first.

From the project root, use the stable path below. To make `nomoo-dev` available in another shell, optionally link it into an existing directory on your PATH. The second command assumes `~/.local/bin` exists and leaves existing files in place.

```sh
.build/releases/Nomoo-latest-dev/Nomoo.app/Contents/Helpers/nomoo-dev capabilities --json
ln -s "$PWD/.build/releases/Nomoo-latest-dev/Nomoo.app/Contents/Helpers/nomoo-dev" "$HOME/.local/bin/nomoo-dev"
```

These examples put `--api 2` before the command name. Always specify the API version in scripts, especially for [commands that retain legacy behavior](#compatibility-with-older-scripts), such as `workspace list`, `desk new`, and `file open`.

```sh
nomoo --api 2 here --json
nomoo --api 2 tree
nomoo --api 2 tab list --desk self --json
```

The first command shows the calling Tab and its parents. The second lists open windows and Workspaces. The third lists every Tab in the caller's Desk, including regular Tabs hidden in the sidebar.

**Local access.** By default, local programs running under your macOS account can use the CLI to read terminal output, send input, and run commands. To disable this, turn off **Allow CLI access to terminals** in **Settings → General → Privacy**. This setting affects only the `terminal` command family. IDs identify targets and grant no permissions. Keep terminal output, paths, and metadata out of public logs. See [Local privacy](USAGE.md#local-privacy).

## Open a path

Pass one existing local path to open it in the foreground. Relative paths start in the shell’s current directory. A folder selects a Workspace bound to it in the calling window, or creates one if needed. A file opens in the calling Desk and reuses an existing tab. Outside Nomoo, the command uses the current Nomoo window. Start the app first.

```sh
nomoo .
nomoo ~/Projects/nomoo
nomoo README.md
nomoo Sources/main.swift:100
```

Line numbers start at 1. A literal filename such as `notes.txt:12` wins over the line suffix. Commands take precedence over bare filenames. Use `./tree` or `./-notes` for names that resemble commands or options. The shorthand is silent on success. For scripts, use the explicit commands below.

## Help and command discovery

| Command | Purpose |
|---|---|
| `nomoo --version` | Show the app version associated with the bundled CLI. |
| `nomoo help`, `nomoo help tab move --json` | Read local help or see how to use a specific subcommand. |
| `nomoo schema --json` | Inspect this CLI version's commands, object types, and exit codes offline. |
| `nomoo capabilities --json` | Query the running instance's `instanceId`, `apiVersions`, and `actions`. Use this command to check whether terminal access is available. |
| `nomoo completion zsh` | Print a completion script. Also supports `bash` and `fish`. Leaves your shell configuration unchanged. |

Use the CLI for automation. The underlying connection protocol is private. Query state on demand and use `terminal wait` to wait for a change in a specific terminal.

## Finding and switching targets

This and subsequent command tables omit the `nomoo --api 2` prefix. Replace `TYPE` with `window`, `workspace`, `desk`, `pane`, `tab`, `split`, or `session`. Square brackets mark optional arguments.

| Command | Scope and result |
|---|---|
| `here` | Return the calling terminal's Tab and its current parents. |
| `tree` | Show the logical hierarchy as text. JSON output is an ordered array of objects that includes split nodes and sessions. |
| `list` | List Tabs in the caller's Workspace by default. Explicit filters set the scope. |
| `TYPE list` | By default, list all objects of this type across all open windows in the instance. |
| `get ID`, `TYPE get ID` | Look up one object. For manual queries, you can use a unique short ID. |
| `TYPE current` | Look up the object of this type associated with the calling terminal. Splits have no `current` command. |
| `focus ID`, `TYPE focus ID` | Switch to the specified object. Accepts unique short IDs. Splits cannot receive focus. |
| `workspace next [ID]`, `desk prev [ID]`, etc. | Cycle through Workspaces in a window, Desks in a Workspace, or panes and Tabs in a Desk. All four types support `next` and `prev`, starting from the caller by default. |
| `window new`, `window sidebar [ID]`, `window fullscreen [ID]` | Create a window, toggle the sidebar, or toggle full screen. |

`tree` and list commands support `--window`, `--workspace`, `--desk`, `--pane`, and `--tab`. All filters must refer to objects on the same branch of the hierarchy. Incompatible filters return `CONFLICT`.

Use `self` to target the caller and `focused` to query the current keyboard focus. Outside Nomoo, use `tree --json` to find full IDs first. Variables such as `$tab` in the examples stand for full IDs you have already retrieved. For object fields and environment variables after a Tab moves, see [IDs and caller context](CLI-CORE.md).

## Creating and updating objects

`new` creates content in the background and keeps focus on the Tab where you're typing. Creating a Workspace or Desk also creates its first terminal. The result includes three objects, `workspace`, `desk`, and `tab`. To get the new Tab ID directly, use `--field tab.id`.

| Command | Target and directory |
|---|---|
| `workspace new [--window ID] [--root DIR]` | Create a Workspace in the target window and optionally assign a root directory. |
| `desk new [--workspace ID]` | Create a Desk in the target Workspace. Desks have no directory of their own. |
| `tab new` | Add a terminal to the target pane. Specify one of `--tab ID`, `--pane ID`, or `--desk ID`. Selecting a Desk uses the pane that last had focus there. |

All three commands accept `--title TEXT` and `--cwd DIR` and default to `self` as the target. An explicit `--cwd` sets only the initial working directory. If you omit it when creating a Workspace or Desk, Nomoo uses the target Workspace's assigned root if available, then falls back to the CLI's current directory. Creating a single Tab defaults to the CLI's current directory.

```sh
nomoo --api 2 workspace set self --title "Release"
nomoo --api 2 desk set self --auto-title
nomoo --api 2 tab set self --status running --meta task=build
nomoo --api 2 tab set self --status "" --unset-meta task
```

`workspace set`, `desk set`, and `tab set` accept `self` or a full ID. `--auto-title` and `--title` are mutually exclusive. An empty status clears the existing one. You can repeat `--meta KEY=VALUE` and `--unset-meta KEY`. Each object holds up to 8 string pairs. See [field limits](CLI-CORE.md#titles-status-and-metadata).

Only Workspaces support `--root DIR` and `--clear-root`. Use `workspace get self --field rootDirectory` to read the explicitly assigned root and `workspace root [ID] --explain` to see [how Nomoo chooses a directory](WORKSPACE-ROOT.md). Changing the root leaves the working directories of running processes unchanged.

## Splitting panes and opening files

Run this example from the repository root. It creates a Desk in the background, gets its terminal Tab ID, and opens a file on the right side of that Desk. Only the last command switches focus.

```sh
(
  set -e
  anchor=$(nomoo --api 2 desk new --title Review --field tab.id)
  file=$(nomoo --api 2 file open 'demo/report.py#L8' --tab "$anchor" --placement right --field tab.id)
  nomoo --api 2 focus "$file"
)
```

`file open PATH [--tab ID] [--placement right]` resolves relative paths from the CLI's current directory. You can include a line number. The target must be on a **Desk that is currently hidden**. If the file is already open on that Desk, Nomoo reuses its Tab. A visible target Desk returns `CONFLICT`. To open a file directly in the foreground, run `nomoo file open demo/report.py --line 8` in the calling terminal. This command intentionally uses the legacy interface.

| Task | Commands |
|---|---|
| Create or adjust a split | `pane split`, `pane resize`, `pane swap`, `pane merge` |
| Move an existing Tab or give it a pane of its own | `tab move`, `tab split` |
| Save, validate, and import a layout | `layout export`, `layout check`, `layout apply` |

See [Splits and layouts](CLI-LAYOUT.md) for directions, ratios, moves between Desks, and the template format. Templates contain local paths. Review them before sharing.

## Terminals, notifications, and keyboard shortcuts

| Command family | Actions |
|---|---|
| `terminal` | Use `read`, `screen`, `capture`, and `selection` to inspect content. Check runtime state with `status`, `size`, `cwd`, and `process`. |
| `terminal` | Send input or keystrokes with `type`, `paste`, `key`, `submit`, `interrupt`, and `eof`. Use `wait` to wait with a time limit and `spawn` to start a process in a new terminal. |
| `notify` | Use `--kind waiting` to request attention, or set the kind to `done` or `failed`. Requires `--title`. Also accepts `--body`, `--tab`, `--silent`, and `--request-id`. |
| `notification` | Query with `list`, `unread`, or `get`. Mark a notification as read with `read`, jump to its source with `focus`, or remove notifications with `clear`. |
| `keybinding` | Use `list`, `get`, `check`, `set`, and `reset` in the `app`, `activity`, or `editor` scope. |
| `action list`, `action run ACTION [--tab ID]` | List menu actions, shortcuts, and availability, or run a foreground action. The target must be the selected Tab in the active window. |

Check the target before reading from or writing to a terminal. Pasting multiple lines can run commands immediately. See [Terminal operations](CLI-TERMINAL.md) for session constraints, foreground process checks, and wait conditions. See [Keyboard shortcuts](KEYBINDINGS.md) to change bindings and check for conflicts.

**Status and notifications are independent.** Setting a status sends no notification, and reading a notification leaves the status unchanged. Use `--silent` for in-app delivery only. A result of `accepted` means Nomoo accepted the request. Whether macOS displays a banner also depends on system settings and permissions. See [Notifications and status](NOTIFICATIONS.md).

## Automation examples

### Get notified when a task finishes

Replace `make test` with your project's test command. This subshell preserves the test command's exit code even if the notification fails.

```sh
(
  rc=0
  make test || rc=$?
  result=done
  if [ "$rc" -ne 0 ]; then result=failed; fi
  nomoo --api 2 notify --kind "$result" --title "Tests ($rc)" || :
  exit "$rc"
)
```

### Create a Desk and a Tab in sequence

`batch [FILE|-] [--continue-on-error]` accepts a JSON array. Omit the file or pass `-` to read from standard input. This example creates a Desk, adds a Build Tab to it, and sends an in-app notification.

```sh
nomoo --api 2 batch --json <<'JSON'
[
  {"id":"dev","action":"desk.new","params":{"workspace":"self","title":"Dev"}},
  {"id":"build","action":"tab.new","params":{"desk":{"$ref":"dev.desk.id"},"title":"Build"}},
  {"id":"state","action":"tab.set","params":{"id":{"$ref":"build.tab.id"},"status":"waiting"}},
  {"id":"review","action":"notify","params":{"tab":{"$ref":"build.tab.id"},"kind":"waiting","title":"Please review the build","silent":true}}
]
JSON
```

- A batch accepts 1–32 steps and up to 128 KiB of input. Each step needs a unique `id` of up to 40 characters. Start with an English letter, then use letters, digits, underscores, or hyphens.
- `action` supports `new`, `get`, `set`, and `focus` for `workspace`, `desk`, and `tab`, plus `file.open` and `notify`. Drop the leading `--` from parameter names. Specify the target object in `params.id` and the notification request ID in `requestId`.
- `new` accepts a parent, `title`, and `cwd`. `set` accepts `title` and `status`. Workspaces also support `root`. `file.open` accepts `path` and an optional `tab`. `notify` accepts `kind`, `title`, `body`, `tab`, `requestId`, and `silent`.
- `silent` is a Boolean. Other values are strings or a `$ref` pointing to a string field in an earlier step's result. Nomoo checks the parameter structure and reference order for the whole batch up front, then validates the resolved parameters as each step runs.
- Execution stops at the first failure by default. Add `--continue-on-error` to continue with independent steps. Each step's reported `state` is `completed`, `failed`, or `skipped`. If any step fails, the batch exits with a nonzero code. Completed actions remain in effect.

## Archiving and closing

`workspace close [ID] [--dry-run]` archives a Workspace. You can reconnect to running sessions if the original window still holds them. Restoring from disk starts new shells. In the entries returned by `workspace history`, `inMemory` means the original window still holds the Workspace and `running` means at least one terminal session is alive.

During an archive, terminal commands targeting that Workspace and layout changes in its window can return `BUSY`. Nomoo saves the layout in the background and defers autosaves from other windows until the archive finishes. Wait for the reply before closing, deleting or reopening another Workspace. You can still read and send input to existing terminals in other Workspaces. Nomoo checks that the client is connected and the request has time left before committing the layout. A timeout after that check can leave the archive committed.

```sh
nomoo --api 2 workspace history --json
nomoo --api 2 workspace reopen "$workspace" --focus --json
```

Set `$workspace` to the full ID from a history entry. Omit `--focus` to restore in the background. The returned `reusedSessions` field tells you whether Nomoo reused sessions. With read-only storage, you can still query history, but archiving, reopening, and deleting return `BUSY`. If an archive or restore request gets no response, check the active Workspace list and history before trying again.

**The following operations end sessions or permanently delete history.** `tab close`, `pane close`, and `desk close` close the specified content. Closing the last Tab also removes the empty Desk. If the Workspace becomes empty, Nomoo removes it without archiving it. `workspace delete ID` accepts only the full ID of an archived Workspace.

Reopening and deleting a Workspace write the layout in the background. Wait for the reopen reply or the final deletion status before starting another archive operation. Before stopping a job in a closed Workspace, Nomoo checks that it can save both the active layout and the archive. If storage fails after shutdown, the archive can remain available, but stopped jobs must be restarted.

First, preview the operation with the full target ID. Check `tabIds`, `sessionIds`, `foreground`, `dirtyTabIds`, `removesDesk`, and `removesWorkspace`. Save any unsaved edits.

```sh
nomoo --api 2 tab close "$tab" --dry-run --json
```

When you're ready to confirm, set `$revision` to the `revision` returned by **that same preview**. Run this command from another Tab to avoid closing the calling terminal.

```sh
nomoo --api 2 tab close "$tab" --yes --if-revision "$revision" --json
```

Each preview is valid once for up to 60 seconds. Nomoo keeps only the latest 64 previews. Incomplete confirmation returns `CONFIRMATION_REQUIRED`. An expired or invalid preview, changes to the target or task, or unsaved files return `CONFLICT`. Run and check a new preview before proceeding.

The confirmation response includes `operationId` and `state`. Set `$operation` to that ID and check progress with `nomoo --api 2 operation get "$operation" --json` as needed. Nomoo keeps up to 128 operation records and clears them on exit. A successful command means Nomoo accepted the request. **Only `completed` means the operation has finished successfully.**

| `state` | Meaning |
|---|---|
| `pending` | In progress. Check again later. |
| `completed` | Nomoo closed or deleted the target and saved the change. |
| `blocked` | An editor or task prevented closure. Nomoo never force-quits it automatically. |
| `conflict` | The content, task, or target changed. |
| `failed` | The operation failed. Check `message`. Even if the Tab remains open, programs that exited will stay stopped. |

## Script output and exit codes

For commands that support structured output, choose one of the following modes. Specify each single-value option only once. You can repeat `--meta` and `--unset-meta` for different keys.

| Option | Behavior |
|---|---|
| `--json` | Print JSON to standard output. Success includes `api`, `requestId`, `ok`, and `data`. Failure includes `ok: false` and `error`. Batch failures also include per-step results. |
| `--field PATH` | Read a path relative to `data`, such as `desk.id` or `0.title`. Array indices start at 0. |
| `--quiet` | Suppress normal output. Always check the exit code. |

The CLI rejects an empty `--field` path before execution. If the path is valid but the result lacks that field, extraction fails even though the command may have completed. Before retrying an operation such as creating an object, writing to a terminal, or sending a notification, query the target first.

| Exit code | `error.code` |
|---|---|
| 0 | Success |
| 1 | Unclassified error |
| 3 | `NO_CONTEXT`, `TARGET_GONE`, `NO_UNREAD` |
| 4 | `UNSUPPORTED` |
| 5 | `DENIED` |
| 6 | `CONFIRMATION_REQUIRED` |
| 7 | `AMBIGUOUS`, `BUSY`, `CONFLICT` |
| 8 | `TIMEOUT` |
| 9 | `UNREACHABLE` |
| 10 | `TOO_LARGE` |
| 64 | `INVALID_ARGUMENT` |

An encoded request can be up to 16 KiB and a response up to 256 KiB. An operation already in progress may finish after a timeout or disconnection. Only some read-only requests return `error.retryable: true` on communication errors. The `requestId` field identifies the current output. For protection against duplicate requests on retry, follow the notification or terminal command's instructions for `--request-id`.

## Compatibility with older scripts

If you omit `--api 2`, some commands retain their legacy arguments, output, and focus behavior. The table below omits only `nomoo`. The legacy `--target` usually identifies a content Tab and can be inherited from the calling terminal.

| Legacy syntax | Behavior |
|---|---|
| `workspace list --json` | Print the Workspace array directly. The top-level `paneID` identifies the focused Tab, while `tabs[].paneID` identifies a layout pane. |
| `workspace new --name NAME [--cwd DIR]` | Return the new Workspace UUID. |
| `desk list`, `desk new [--target TAB]`, `desk focus UUID` | List, create, or switch Desks. The aliases `group` and `layout new` remain available for existing scripts. |
| `tab new [--target TAB]`, `pane split --target TAB --right` | Create a Tab and return its UUID. Splits also support `--down`. |
| `tab move --target TAB --beside TAB [--down]` | Move a Tab next to the target. Use `--merge` to move it into the target pane instead. |
| `set --target UUID` | Change the `--title` or `--status` of a Workspace, Desk, or Tab. |
| `notify --status done --title TEXT` | The legacy status accepts only `done` and `failed`. |
| `file open PATH [--line N] [--target TAB]` | Open or reuse a file in the foreground. Line numbers start at 1. |
