# Nomoo configuration

English · [简体中文](zh-CN/CONFIGURATION.md) · [Documentation](README.md)

## Data locations

**Nomoo** and **Nomoo Dev** can run side by side. Each has its own settings, Workspaces, saved terminal output and local CLI connection. Both use your macOS account, so changes to project files, shell configuration or external tools are visible to both apps.

| App | Configuration | Workspaces and saved output |
| --- | --- | --- |
| Nomoo | `~/.config/nomoo/` | `~/Library/Application Support/Nomoo/` |
| Nomoo Dev | `~/.config/nomoo-dev/` | `~/Library/Application Support/Nomoo Dev/` |

Xcode and all [local development packages](Packaging.md#app-identity-and-versions) use the Nomoo Dev directories. Set privacy preferences separately in each app.

## Configuration files

The Settings window writes directly to the files in the current app's configuration directory. After editing them by hand, press **⇧⌘,** to reload. Nomoo applies changes only after all three files pass validation. If a file has changed externally, Nomoo refuses to overwrite it. Reload before saving.

If damaged app settings or shortcuts prevent Nomoo from reading privacy preferences at startup, it temporarily disables CLI access to terminals and saving terminal output. Changing an available Ghostty option or theme leaves both protections in place. Repair the files and reload to apply their privacy preferences. If a reload fails during normal use, Nomoo keeps the last valid configuration.

| File | Purpose |
| --- | --- |
| [settings.jsonc](schemas/settings.schema.json) | App, Workspaces, sidebar, terminal behavior, appearance, editor, notifications, privacy, file opening and formatting |
| [keybindings.jsonc](schemas/keybindings.schema.json) | App shortcuts and additional editor rules |
| `ghostty.conf` | Native Ghostty options kept separate from your personal Ghostty directory |
| `assets/wallpaper.png` | Custom background image |

Both JSONC files support comments and trailing commas. The links above point to local JSON schemas you can associate with the files in your editor. Nomoo performs the final validation of shortcut conflicts and external commands.

## Settings

Here is an example `settings.jsonc`. Remove a property to restore its default. An empty object `{}` uses all defaults. The UI usually writes only values that differ from the defaults. Nomoo tries to preserve formatting when changing one existing value. Adding or removing properties, editing arrays and making bulk changes can reformat the file and move comments to the top.

```jsonc
{
  "language": "zh-Hans",
  "sidebar": { "autoCollapseSingleVisibleTab": false },
  "terminal": { "shutdownSeconds": 8 },
  "appearance": { "colorMode": "system" },
  "font": { "size": 15 },
  "editor": {
    "tabSize": 2,
    "[swift]": { "editor.tabSize": 4 }
  },
  "formatters": ["swift = swift-format"],
  "privacy": { "allowTerminalCLI": false }
}
```

`appearance.colorMode` accepts `dark` (default), `light` or `system`. This affects main and auxiliary windows, the default terminal palette, Monaco and file previews. Explicit Ghostty colors and imported themes take precedence. When macOS Reduce Transparency or Increase Contrast is enabled, Nomoo temporarily disables wallpaper, tint and blur while preserving the saved settings.

`openWith.openCommands` and `formatters` are arrays of strings. Enter only commands you trust. Use Settings to change the global font, window appearance and editor options. Ghostty directives retain their native syntax. Preserve comments and ordering when editing by hand.

## Terminal and appearance

Use **Settings → Appearance** to adjust the font, size, line height, stroke and ligatures. Terminals, files, the sidebar and auxiliary windows share one background. Window transparency and blur are independent even without an image. Background images have separate opacity and blur controls. Graphite is the default tint. Clear removes only the tint. All windows preview adjustments live. If the window blur interface is unavailable, Nomoo falls back to a system material.

Use **Settings → Terminal** to adjust the cursor, contrast and scrolling. The scrollback limit defaults to 10 MB. Changes affect new terminals only. Some TUIs set the cursor or control scrolling themselves. Resetting terminal settings preserves imported themes and settings from other pages.

Under **Terminal → Input and windows**, Option acts as Alt by default, new windows inherit the current directory and selecting text copies it to the system clipboard. The corresponding `ghostty.conf` directives are shown below.

```ini
macos-option-as-alt = true
window-inherit-working-directory = true
copy-on-select = clipboard
```

Set directory inheritance for new Tabs, Desks and splits separately under General. See [Workspace folders](WORKSPACE-ROOT.md).

### Ghostty appearance

In **Settings → Appearance → Terminal theme**, choose a local Ghostty configuration or theme file. Nomoo reads the source without modifying it and writes validated appearance entries to a marked block at the start of `ghostty.conf`. Imports and resets take effect immediately. Put manual directives after that block. Global font overrides apply last. Nomoo skips recursive `config-file` loading and keeps OSC access to the system clipboard disabled for terminal programs.

- Font settings include `font-family`, `font-family-bold`, `font-family-italic`, `font-family-bold-italic` and `font-size` from 6 to 72.
- The theme's solid background is ignored. Base colors use six-digit RGB for `foreground`, `cursor-color`, `cursor-text`, `selection-background` and `selection-foreground`.
- Custom colors use `palette` indices 0–255 and six-digit RGB values.

To reuse a theme, choose a theme file containing the actual color values.

## External open commands

Configure commands for URLs and specific extensions under **Settings → General**. The following examples send websites, source files and Markdown files to installed apps.

~~~text
url = /usr/bin/open -a "Google Chrome" {target}
.swift, .rs = code --goto "{target}:{line}"
.md = /usr/bin/open -a Typora
~~~

Use one rule per line. A leading `#` marks a comment. Extension matching ignores case and prefers the longest match. `{target}` expands to an absolute path or full URL. Nomoo appends it if omitted. `{line}` defaults to 1.

Use an absolute path or an executable on `PATH`. Nomoo does not interpret shell expressions, pipelines or aliases. Configure only trusted programs and avoid executing filenames or URLs as scripts. Remove or comment out a rule to restore built-in behavior.

## Shortcuts

The seven groups in `keybindings.jsonc` determine where bindings are stored without changing shortcut priority. For native commands, enter a key combination or an empty string to unbind. Remove the property to restore its default. Add editor bindings under `editor.rules`, which supports existing `when` conditions and two-step chords. See [keyboard shortcuts](KEYBINDINGS.md).

```jsonc
{
  "global": { "quickFile": "" },
  "desk": { "splitRight": "alt+cmd+r" },
  "editor": {
    "nomoo.format": "ctrl+alt+l",
    "rules": [
      { "command": "editor.action.commentLine", "key": "cmd+k cmd+c", "when": "editorTextFocus" }
    ]
  }
}
```

## Upgrading

**Moving from an older development build?** Earlier builds used the release directories. Quit that build before upgrading. Nomoo Dev leaves those files in place and starts with its own data. To reuse your settings, quit both apps, back up any existing files and copy only `settings.jsonc`, `keybindings.jsonc` and `ghostty.conf` into `~/.config/nomoo-dev/`. Keep Workspace files and terminal history in their original location.

When upgrading an older configuration format, each app backs up the old `settings.json`, `monaco.jsonc` and `wallpaper.png` under `backups/<UUID>/`. After writing and reading back the new configuration, Nomoo removes old regular files only when they still match the backup. Symbolic links stay in place. App bindings take priority over conflicting legacy editor rules. Find skipped rules in `conflicts.jsonc` in the same backup directory. Resolve conflicts, append the rules you want to `editor.rules` and reload.

To roll back, quit the affected app, save a separate copy of its new configuration and assets, then restore the old files to its configuration directory. Keep backups containing personal preferences and commands out of public repositories. Workspaces, session history and runtime data are stored separately.
