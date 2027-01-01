<p align="center">
  <img src="brand/AppIcon.appiconset/icon_128x128@2x.png" width="96" alt="">
</p>

<h1 align="center">Nomoo</h1>

<p align="center">
  <strong>A native macOS terminal for coding agents, powered by Ghostty.</strong><br>
  Run agents in parallel, review their changes, and jump back when one needs you.
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#build-and-run">Build</a> ·
  <a href="#try-nightfall">Demo</a> ·
  <a href="docs/CLI.md">CLI</a> ·
  <a href="docs/README.md">Docs</a> ·
  <a href="docs/zh-CN/README.md">简体中文</a>
</p>

![The Nightfall workspace in Nomoo. amtop shows CPU and memory above the terminal, with a Markdown report on the right. The sidebar shows Codex running, tests complete and OpenCode waiting.](docs/images/nomoo.png)

<p align="center">
  <em>Codex is running. OpenCode is waiting. <a href="https://github.com/Yunie9/amtop">amtop</a> shows CPU and memory usage with sample data.</em>
</p>

## One project, several Desks

Start Codex or OpenCode just as you do today, with your own settings and approval prompts. In the **Nightfall** Workspace above, each task has its own **Desk** — one screen of terminals and files.

**Switch tasks.** Move between Desks with <kbd>⌘[</kbd> and <kbd>⌘]</kbd>. Each keeps its tabs, splits and focus. Your commands keep running.

**Arrange your tools.** Drag a tab to another Desk or move the entire Desk to another Workspace. Press <kbd>⇧⌘E</kbd>, choose **Open in Tab** and drag Files beside a terminal.

**Review changes.** ⌘-click `report.py:16` in terminal output to open the file at line 16. Edit code or preview Markdown and HTML right there. ⇧⌘-click to open the file in your preferred app.

**Return to the right prompt.** Scripts and agent hooks can [set a status or send a notification](docs/NOTIFICATIONS.md) through the CLI without taking focus. Press <kbd>⇧⌘U</kbd> to jump to the tab that sent the latest unread notification.

Nomoo is built with Swift, AppKit and GhosttyKit. It's free, open source and works offline, with no accounts, subscriptions or telemetry.

## Install

**Apple Silicon · macOS 14 or later**

Install Nomoo and the `nomoo` CLI with Homebrew.

```sh
brew install --cask yunie9/tap/nomoo
open -a Nomoo
```

You can also [download the ZIP](https://github.com/Yunie9/Nomoo/releases/latest). The app is ad-hoc signed and has no Apple notarization. If macOS blocks it, see [first-launch instructions](docs/Packaging.md#installing-nomoo).

## Build and run

[Select full Xcode](docs/DEVELOPMENT.md#build-the-application) with Swift 6 and the Metal Toolchain. You'll also need Zig 0.17.0 and Python 3.9+. The first build downloads dependencies.

```sh
git clone https://github.com/Yunie9/Nomoo.git
cd Nomoo
sh scripts/package.sh --check-dev
sh scripts/package.sh --standard
open .build/releases/Nomoo-latest-dev/Nomoo.app
```

**Nomoo Dev** includes the `nomoo` CLI, uses ad hoc signing and keeps its [settings and Workspaces](docs/CONFIGURATION.md#data-locations) separate from the release app.

## Try Nightfall

Try the three-pane layout with [sample data](demo/README.md). The top-left pane opens the Python source. You can follow along without amtop, an agent or an API key. In Nomoo Dev, press <kbd>⌃⌘O</kbd>, choose the cloned repository and run this in the new terminal.

```sh
desk=$(nomoo layout apply demo/nightfall.json --field id) && nomoo focus "$desk"
```

The [template](demo/nightfall.json) opens a new Desk. In the lower-left terminal, already in `demo/`, run `python3 report.py`. Compare the **78 minutes** of exposure with the log on the right.

⌘-click `report.py:8` and then `report.py:16` in the output. The editor above jumps between lines in the same tab.

### Send a review request

Click back into the terminal and run these commands. In a script or agent hook, `self` targets the calling tab even after you switch Desks.

```sh
nomoo --api 2 tab set self --status waiting
nomoo --api 2 notify --kind waiting --title "Review Nightfall" --silent
```

Press <kbd>⌘[</kbd> to switch away, then <kbd>⇧⌘U</kbd> to jump back. The blue dot clears when you read the message. The hourglass stays until you update the status or clear it with `nomoo tab set self --status ""`.

[First session](docs/GETTING-STARTED.md) · [Save your own layout](docs/CLI-LAYOUT.md#reuse-a-desk) · [Automate a terminal](docs/CLI-TERMINAL.md)

## Local data and access

When you reopen Nomoo after a normal quit, it [restores your layout and saved output](docs/USAGE.md#closing-archiving-and-restoring) in fresh shells. You'll need to restart agents and other programs.

By default, programs under your macOS account can read and control terminals via the CLI. On archive or quit, Nomoo saves up to 1 MiB of recent output per terminal as unencrypted text. Disable either feature or clear saved output in [Settings → General → Privacy](docs/USAGE.md#local-privacy). Shell history is separate.

---

<p align="center"><strong>Everything you need. Nothing more.</strong></p>

<p align="center">
  <a href="docs/BRAND.md">Why the horns?</a> ·
  <a href="CONTRIBUTING.md">Contributing</a> ·
  <a href="https://github.com/Yunie9/Nomoo/issues/new/choose">Report an issue</a> ·
  <a href="SECURITY.md">Security</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

<p align="center">
  <a href="LICENSE">MIT</a> © Nomoo contributors · <a href="third-party/NOTICES.md">Third-party notices</a>
</p>
