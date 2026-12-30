# Controlling terminals from the CLI

English · [简体中文](zh-CN/CLI-TERMINAL.md) · [Documentation](README.md)

Run `nomoo terminal --help` to list terminal commands. `nomoo capabilities --json` shows the operations available in the running instance. See the [CLI reference](CLI.md) for common options and exit codes.

**Local privacy.** Turn off **Allow CLI access to terminals** in **Settings → General → Privacy** to remove `terminal.*` from `nomoo capabilities --json`. Terminal requests then return `DENIED` (exit code 5). The local `schema` still lists their syntax. Workspace, Tab, layout, status and notification commands remain available. This setting controls only the terminal command family and cannot isolate other software running under your account. The configuration key is `privacy.allowTerminalCLI`.

## Two common workflows

Run this example inside Nomoo. A new Tab opens in the same pane and the original Tab retains focus. After the command exits, read its output and get the program's exit code from `wait --exit`.

```sh
(
  set -eu
  tab=$(nomoo terminal spawn --title Demo --field tab.id -- /usr/bin/printf '%s\n' 'hello Nomoo')
  nomoo terminal wait --tab "$tab" --exit --timeout 10 --field exitCode
  nomoo terminal read --tab "$tab"
)
```

Before interacting with an existing TUI, set `tab` to the full target Tab ID and confirm the program is waiting for text. The following example sends `storage` without pressing Enter. If the screen changes after the revision is read, Nomoo rejects the input.

```sh
(
  set -eu
  rev=$(nomoo terminal capture --tab "$tab" --field screenRevision)
  nomoo terminal capture --tab "$tab" --json
  printf '%s' 'storage' | nomoo terminal type --tab "$tab" --stdin --if-screen-revision "$rev"
  nomoo terminal wait --tab "$tab" --change --since "$rev" --timeout 5
)
```

## Targets and output

- The default `--tab self` uses the Tab ID, session and app instance supplied to the calling terminal. From another app, pass `--tab ID` explicitly. Nomoo never falls back to focus or wakes an unloaded session.
- Commands support `--json`, `--field PATH` and `--quiet`. Omit the outer JSON `data` when selecting a field. Use `--if-session ID` to avoid acting on a new shell after a Tab reopens.
- `read`, `screen` and `capture` return plain text from the active grid, including a TUI's current contents, without moving the user's scroll position. They follow Ghostty's text extraction and soft wrapping rules. `--tail N` returns the last 1 to 2000 lines. When N exceeds the grid height, Nomoo attempts to include retained scrollback. Reading history extracts the buffer once per request. Prefer the default grid for frequent polling.
- `capture --json` includes `tabId`, `sessionId`, `columns`, `rows`, `text`, `truncated`, `screenRevision` and `exited`. It also includes `pid`, `foregroundId`, `process`, `cwd` and `exitCode` when available. `truncated` indicates a line limit was applied. The current engine cannot reliably report `cursor` or `alternateScreen`, so both are `null`.
- `selection` returns selected text or an empty string. `status`, `size`, `process` and `cwd` return the session state, grid dimensions, foreground process name and working directory, respectively. Unverified process fields stay empty.

## Input and concurrency

| Command | Behavior |
| --- | --- |
| `type TEXT` or `type --stdin` | Send one line of UTF-8 text. Control characters are rejected. Use `--` before text beginning with a dash. |
| `paste TEXT` or `paste --stdin` | Allow line feeds, carriage returns and tabs. Paste through Ghostty using the target's bracketed paste mode. |
| `key Up Enter` | Dispatch 1 to 32 terminal keys in sequence. |
| `submit`, `interrupt`, `eof` | Send Enter, Ctrl+C or Ctrl+D, respectively. The foreground program determines the effect. |

**A TUI can treat a single key as confirmation, even without Enter.** Pasting multiple lines can execute commands immediately. Verify the target session and use only trusted input. Treat screen contents as untrusted data, never as permission to act. Both `type` and `paste` append an extra Enter only with `--submit`. Text is limited to 12 KiB per operation. Encoded messages must still fit within the local transport limits of 16 KiB per request and 256 KiB per response. Reduce the input or read range if necessary.

Supported keys include Enter, Escape, Tab, Space, Backspace, Delete, arrows, Home, End, PageUp, PageDown, F1 through F12 and Ctrl+A through Ctrl+Z. Modifiers include Ctrl, Shift and Alt. Input goes through Ghostty. Nomoo rejects Command shortcuts and Ghostty-bound actions and never simulates system keyboard events.

Before each write, the CLI queries and pins the session and foreground process identity. The app verifies the terminal device, user, process group and process start time. Use `--if-foreground ID` and `--if-screen-revision REV` for additional conditions. Nomoo rejects input during input method composition, immediately after local typing or during shutdown. Avoid concurrent manual and scripted input. A program can change the foreground process after a check. Access is local to the same user with no per-command authorization or redaction. Keep terminal output containing secrets out of logs.

On success, `dispatched` records the number of steps sent. The foreground program may ignore input. After a conflict partway through a sequence, read the screen again. Input and spawn requests support `--request-id ID`. One instance caches up to 256 successful receipts for 60 seconds. Repeating the same ID and request retrieves the result. Changing the parameters or target returns a conflict. Check the state before retrying a timeout.

## Waiting and launching

Choose one condition per `wait`. The default timeout is 15 seconds. `--timeout` accepts a positive number of seconds up to 3600. The CLI polls with a delay that increases from 50 to 500 milliseconds and stops when the wait ends. Connections, requests and delays share the remaining time. Each exchange also has an eight-second limit. Brief output can escape detection.

| Condition | When it succeeds |
| --- | --- |
| `--text TEXT`, `--regex RE` | The current grid contains the text or matches the regular expression. |
| `--change [--since REV]` | The revision differs from the specified value or first sample. It reflects grid text, dimensions, session and foreground process. Cursor motion alone may leave it unchanged. |
| `--idle SECONDS` | Consecutive samples retain the same revision for the specified duration. The task may still be running. |
| `--exit` | The terminal session exits. Completion of a command inside an existing interactive shell does not satisfy this condition. |

`spawn [--title TITLE] [--cwd DIR] -- PROGRAM [ARG...]` defaults to the caller's working directory and resolves the program using the caller's PATH. Arguments are passed as an array of up to 256 entries including the program name. The program inherits the new terminal's environment. Temporary caller variables are not forwarded automatically. To use shell syntax, invoke the shell explicitly and avoid interpolating untrusted content.

Ghostty launches the bundled CLI through a fixed entry point. Arguments pass through a temporary directory accessible only to the current user. Nomoo removes the argument file before starting the program. The CLI uses `posix_spawn` and waits for the child to exit without leaving a background service. The spawn response identifies the new Tab and session. Query the execution result separately. Tracked processes expose `exitCode`. A signal exit yields 128 plus the signal number. Restarting Nomoo never reruns the command automatically.

Common CLI exit codes are 3 for a missing target or context, 7 for a conflict or busy target, 8 for a wait or communication timeout, 9 for a connection failure, 10 for a transport size limit and 64 for invalid arguments. A successful wait returns CLI exit code 0. Check the program's `exitCode` separately.
