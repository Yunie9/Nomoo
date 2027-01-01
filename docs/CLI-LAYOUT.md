# Splitting panes, moving Tabs and reusing layouts

English · [简体中文](zh-CN/CLI-LAYOUT.md) · [Documentation](README.md)

Run these examples in a Nomoo terminal. In scripts, use the full IDs returned by commands. From an external process, specify the target with `--pane`, `--desk` or `--workspace`.

## Adjust a layout

```sh
# Give the new terminal 40% of the original area on the left
new=$(nomoo pane split --direction left --ratio 0.4 --title Build --field id)
side=$(nomoo tab get "$new" --field paneId)

nomoo pane resize "$side" --ratio 0.3
nomoo pane swap "$side" --with self
nomoo pane merge "$side" --with self

# Move the existing Tab below the caller, then return it to the original pane
nomoo tab split "$new" --pane self --direction down
nomoo tab move "$new" --pane self
```

- `pane split [PANE | --pane ID | --tab ID]` splits to the right by default. Choose `left`, `right`, `up` or `down` and optionally set the starting directory with `--cwd DIR`. The command returns the new Tab.
- `pane resize PANE --ratio N` adjusts a pane's share of its immediate parent split. When creating a split, the ratio describes the new area. Values range from 0.1 to 0.9 and default to 0.5. Insufficient space returns a conflict.
- `pane swap A --with B` exchanges two panes in the same Desk. `pane merge A --with B` appends all Tabs from A to B, removes A and returns the remaining pane.
- `tab move TAB --desk DESK` appends the Tab to the remembered pane of a Desk in the same Workspace. Use `--pane PANE` to target a particular pane. The Tab and shell session keep their IDs. An empty source Desk is removed automatically.
- Layout commands preserve the Tab receiving input. An operation that would move it into the background returns a conflict. Explicitly switch to another Tab before moving it. Use `nomoo focus ID` to bring a target to the foreground.
- Existing scripts using `pane split --target TAB --right`, `tab move --target TAB --beside TAB` and `layout new` retain their original behavior.

If a split returns `CONFLICT`, read the message before retrying. An open dialog or active text composition can block changes to the visible Desk. If space is limited, enlarge the window or adjust the ratio. A terminal startup failure requires a different check. Scripts should branch on the error code, since the wording may change.

## Reuse a Desk

```sh
nomoo layout export > desk.json
nomoo layout check desk.json
desk=$(nomoo layout apply desk.json --field id)
nomoo focus "$desk"
```

`layout export [--desk ID]` writes the raw template to standard output. With `--json` the template appears under `data`. Templates include absolute paths, so review personal directories and filenames before sharing. `layout check` validates the structure, directories and files in the current instance and returns pane and Tab counts. `layout apply FILE [--workspace ID]` runs the same checks and adds a new Desk in the background. Terminal, file and tool views load on first use. Existing layouts stay intact. Use `-` for standard input or set `--cwd` to override the base for relative paths. By default, paths resolve from the template's directory or, for standard input, the caller's directory.

```json
{
  "version": 1,
  "title": "Review",
  "focus": 0,
  "split": "horizontal",
  "ratio": 0.6,
  "children": [
    {"tabs": [{"type": "terminal", "title": "Build", "cwd": "."}]},
    {"tabs": [{"type": "file", "path": "README.md"}], "selected": 0}
  ]
}
```

Use `{"type":"files","cwd":"."}` or `{"type":"activity"}` for tool tabs. Both accept optional `title` and `cwd` fields and start no shell. Exporting a Files tab records the current browsing directory in `cwd`. Queries, filters and notifications stay out of the template. Templates with tool tabs require Nomoo 0.1.1 or later.

`horizontal` places panes side by side and `vertical` stacks them. `ratio` gives the first child's share. `focus` indexes panes from left to right and top to bottom. `selected` indexes Tabs inside a pane. Both start at zero. Imports assign fresh IDs and omit running state, history, status, drafts and credentials. Only the fields shown here are accepted. Templates containing commands, environment settings or other unknown fields are rejected. The limits are 64 Tabs, 12 levels of splits and a 16 KiB encoded request.
