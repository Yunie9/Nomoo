[简体中文](https://github.com/Yunie9/Nomoo/blob/v0.1.0-alpha.1/docs/releases/v0.1.0-alpha.1/zh-CN.md)

**Source preview · Apple Silicon · macOS 14 or later**

Nomoo is a native Mac terminal built on Ghostty for working with coding agents. Run your usual agent in one pane, keep tests running in another, and open a failing line of code beside the output.

### What to try

- **Give each task a Desk.** Switch between independent split layouts in the same Workspace. Each Desk remembers which Tab had focus.
- **Follow a file reference.** ⌘-click a path in terminal output to open it alongside the terminal. Use ⇧⌘-click to open it in your preferred app.
- **Come back when a task needs you.** Send a notification from a script with the bundled `nomoo` CLI. Press ⇧⌘U to jump to the Tab that sent the latest unread notification.

### Get started

This first preview ships as source only. [Check the build requirements](https://github.com/Yunie9/Nomoo/blob/v0.1.0-alpha.1/README.md#build-and-run), then build this version of Nomoo Dev.

```sh
git clone --branch v0.1.0-alpha.1 --depth 1 https://github.com/Yunie9/Nomoo.git
cd Nomoo
sh scripts/package.sh --check-dev
sh scripts/package.sh --standard
open .build/releases/Nomoo-latest-dev/Nomoo.app
```

[Try Nightfall](https://github.com/Yunie9/Nomoo/blob/v0.1.0-alpha.1/README.md#try-nightfall) to explore a split workspace without installing an agent.

### Before you start

- Reopening Nomoo restores layouts and saved output. Restart any programs that were running when you quit.
- By default, programs running under your macOS account can control terminals through the CLI, and recent output is saved locally in plain text. [Review privacy settings](https://github.com/Yunie9/Nomoo/blob/v0.1.0-alpha.1/README.md#local-data-and-access).
