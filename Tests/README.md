# Testing Nomoo

English · [简体中文](../docs/zh-CN/TESTING.md) · [Documentation](../docs/README.md)

Run commands from the repository root. Start with the basic checks, then choose tests relevant to your changes. Graphical tests need a logged-in macOS desktop. For keyboard and focus checks, unlock the screen and run one test at a time to prevent other windows from receiving input.

## Basic checks

| Change | Command | Coverage |
| --- | --- | --- |
| Documentation or project metadata | `sh scripts/ci.sh --static` | Local links, script syntax, project settings and license manifests |
| Application or CLI | `sh scripts/ci.sh` | Static checks plus engine checkout and cache failures, release tags, CI artifact collection, CLI build and offline help, development and release data paths, CLI routing, terminal titles, shortcuts, configuration, Workspace persistence, queued output clearing and zsh history |
| Offline editors | `sh scripts/check-editors.sh` | Rebuild [Monaco](../Build/Monaco/README.md) and [Milkdown](../Build/Markdown/README.md) with Node.js and npm and compare the HTML and notices |

These checks run without launching Nomoo or compiling GhosttyKit. The first build may need network access to download dependencies. See the [development guide](../docs/DEVELOPMENT.md) for toolchain requirements.

## Application and CLI

First build a development package using the [packaging guide](../docs/Packaging.md). Run `sh Tests/package.sh` to check the unpacked CLI and verify that damaged checksums, manifests and terminal defaults are rejected on temporary copies.

These suites launch a separate test instance from the package with temporary state and a dedicated connection. Keep tests away from personal sessions.

```sh
app=.build/releases/Nomoo-latest-dev/Nomoo.app
python3 Tests/workflows.py "$app/Contents/MacOS/Nomoo" "$app/Contents/Helpers/nomoo"
```

Replace `workflows.py` with any script below and keep the same two arguments.

| Script | Coverage |
| --- | --- |
| [workflows.py](workflows.py) | IDs and metadata, session targeting, background jobs, notifications and navigation between windows |
| [cli_control.py](cli_control.py) | Foreground path shortcuts, batches, queries and operations during close, repeated close attempts, terminal access restrictions and output saving |
| [workspace_recovery.py](workspace_recovery.py) | Interrupted archive and reopen operations, blocked deletion with a live job, replacement after archiving the last Workspace, write locks, save failures, retries and cold starts |
| [quit_recovery.py](quit_recovery.py) | Save failures on quit, preserving input, retries and quick exits |
| [layout_cli.py](layout_cli.py) | Splits, moves between Desks and file alias conflicts |
| [keybindings.py](keybindings.py) | Shortcut overrides, conflicts and reset |

Terminal I/O and appearance tests take the app bundle path. The startup focus test uses the fixed development path automatically. Adding `--open-folder` checks which Workspace owns a folder opened through Finder on first launch.

```sh
app=.build/releases/Nomoo-latest-dev/Nomoo.app
python3 Tests/terminal_cli.py "$app"
python3 Tests/appearance.py "$app"
swift Tests/StartupFocus.swift --open-folder
```

Recovery tests deliberately interrupt the processes they create. Terminal tests briefly suspend the dedicated instance to check timeouts. Notification tests cover in-app behavior. Verify system banners, denied permissions and navigation from a banner separately on a real Mac.

## Files, shortcuts and editors

These scripts compile and run standalone tests in a graphical session without a packaged app.

| Command | Coverage |
| --- | --- |
| `sh scripts/test-file-panel.sh` | Relative paths, dotfile search, multiple selection, copying, renaming, Trash cancellation, file details and narrow layouts, language switching, choosing an external application, input composition and saving |
| `sh scripts/test-editor-menu.sh` | English and Chinese menus and offline guides, changing and resetting shortcuts, conflicts between editor and pane bindings |
| `sh scripts/test-format.sh` | Built-in and external formatting, selections, undo, timeouts and draft protection. Includes Go when gofmt is installed. |

Use this test for encodings, line endings, file references, conflict copies and asynchronous saves. `Tests/Fixtures/FileMarkdown.swift` is a fixture for native Markdown regression tests. The app uses Milkdown for rich text.

```sh
mkdir -p .build
swiftc -parse-as-library Sources/WindowGlass.swift Sources/File*.swift Sources/QuickNavigation.swift \
  CLI/Shared/WorkspaceRootResolver.swift Sources/WorkspaceState.swift Sources/DocumentPane.swift \
  Sources/MonacoHost.swift Tests/Fixtures/FileMarkdown.swift Tests/FileToolsSmoke.swift -o .build/file-tools-smoke
.build/file-tools-smoke
```

Use real WebKit views to simulate the process termination callback and reject the first idle acknowledgement. Check acknowledged drafts, eviction retry and reload.

```sh
mkdir -p .build/monaco-smoke
cp Sources/NomooCode.html .build/monaco-smoke/
swiftc -parse-as-library Sources/WindowGlass.swift Sources/File*.swift Sources/QuickNavigation.swift \
  CLI/Shared/WorkspaceRootResolver.swift Sources/WorkspaceState.swift Sources/DocumentPane.swift \
  Sources/MonacoHost.swift Tests/Fixtures/FileMarkdown.swift Tests/MonacoLifecycleSmoke.swift -o .build/monaco-smoke/check
.build/monaco-smoke/check --idle
```

The following test covers double Shift, directory inference, changing search scopes, matching relative and absolute paths across projects, the command palette and execution with Return.

```sh
mkdir -p .build
swiftc -parse-as-library CLI/Shared/WorkspaceRootResolver.swift Sources/FileSearch.swift Sources/QuickNavigation.swift \
  Sources/WindowGlass.swift Sources/FileLocalization.swift Sources/FileEditorPreferences.swift \
  Sources/FileLocation.swift Sources/FileReference.swift Tests/QuickNavigationSmoke.swift -o .build/quick-navigation
.build/quick-navigation
```

## Workspace and terminal interaction

[WorkspaceSmoke](WorkspaceSmoke.swift) uses a dedicated app entry point. The example runs `--sidebar`. Change `mode` to any option in the table below. If you already have an upstream GhosttyKit, point `NOMOO_GHOSTTYKIT` to its `.xcframework`. Otherwise follow the [development guide](../docs/DEVELOPMENT.md) to set up the full toolchain.

```sh
(
  set -eu
  mode=--sidebar
  work=$(mktemp -d /tmp/nomoo-workspace.XXXXXX)
  kit=${NOMOO_GHOSTTYKIT:-$(sh scripts/build-upstream-ghosttykit.sh)}
  NOMOO_ENGINE=upstream NOMOO_GHOSTTYKIT="$kit" NOMOO_WORKSPACE_SMOKE=1 \
    NOMOO_APP_PATH="$work/Nomoo.app" sh scripts/build.sh
  echo "$work/result.txt"
  "$work/Nomoo.app/Contents/MacOS/Nomoo" "$work/result.txt" "$mode"
  cat "$work/result.txt"
)
```

| Mode | Focus |
| --- | --- |
| `--tool-tabs` | Workspace ordering, Desk and Tab transfers, disclosure without selection, double-clicking empty space, dropping tabs below the sidebar list, panel promotion, search state, splits and snapshot round trips |
| `--split-guards` | Tab widths, overflow menu, reordering, edge scrolling and cancellation, center and edge drops. Missing targets, marked text, open sheets and insufficient space leave existing tabs and focus intact |
| `--sidebar`, `--buttons` | Always Visible Tabs and Regular Tabs, double-clicking Workspace and Desk titles, collapsing and inline display, number hints, status, unread markers, automatic titles, narrow panes, tab focus and close confirmation |
| `--activity`, `--context` | Notifications and status, search, read state, navigation, shortcuts and IDs in the terminal environment |
| `--navigation`, `--links` | Back and forward, file search, wrapped paths, opening on the right, Markdown and HTML preview and switching to source |
| `--file-io`, `--editor-close`, `--closing-edits` | Reusing files, saving copies on conflict, reads during switches, late Monaco input after staging a close, cancellation and saving the retained draft |
| `--monaco`, `--lifetime` | Focus and undo across panes, model eviction, background terminal output and resource release after hiding or closing |
| `--config-reload`, `--settings`, `--appearance` | Reload and fallback, rebinding menu commands, language changes and live appearance updates |
| `--mac-integration` | Finder paths, English and Chinese guide content and scrolling, Help window focus, appearance, accessibility settings and window restoration |
| `--terminal-search`, `--clear` | History search, focus restoration, preserving scrollback and unsubmitted input after Ctrl+L |
| `--resize`, `--resize-split` | Two-line prompts, resizing windows and panes, actual column counts and buffer contents |
| `--close-recovery`, `--shutdown` | Terminal access in other Workspaces during archival, archive history and window layout write failures, close retries, graceful terminal shutdown, timeouts and session isolation |
| `--grid`, `--visibility` | Multi-pane layouts, terminal visibility and background output |

Each run has its own report directory. On failure, check the printed `result.txt` path. `awaiting_activation` means the test is still waiting for window activation. `activation_unavailable` means it could not obtain foreground focus. Remove private paths and terminal contents from reports and screenshots before filing issues.

To check native input (including multi-file shell arguments, temporary clipboard images and multiline cancellation on a private pasteboard), replace `NOMOO_WORKSPACE_SMOKE=1` with `NOMOO_INPUT_SMOKE=1` at build time and pass only the report path to the executable. To check input, hidden output and cleanup with a real PTY, set `NOMOO_TERMINAL_LIFECYCLE_SMOKE=1` instead. Run that binary with no arguments and read the results in the console.

After UI changes, follow the [design checklist](../docs/DESIGN.md#6-checklist-for-new-views) to inspect rendering and interactions. Verify input method candidates, VoiceOver, Finder drag and drop and system notifications on a real Mac in addition to any simulated input checks.
