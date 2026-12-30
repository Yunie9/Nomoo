# Developing Nomoo

English · [简体中文](zh-CN/DEVELOPMENT.md) · [Documentation](README.md)

[Getting started](GETTING-STARTED.md) · [Packaging](Packaging.md) · [Testing](../Tests/README.md) · [Release process](RELEASING.md)

Run commands from the repository root. The deployment target is macOS 14. The development builds and CI target Apple Silicon. Building the app uses a newer Xcode toolchain than the minimum OS for running it.

## Local checks

With Swift 6, Python 3.9 or later, zsh and the macOS command line tools available, run

```sh
sh scripts/ci.sh --static
sh scripts/ci.sh
```

The first command checks metadata, scripts, documentation links and bundled notices. The second adds a locked SwiftPM build, offline CLI checks and a small set of storage, configuration and terminal tests. SwiftPM may download dependencies on the first run. Neither command starts an interactive terminal window or needs a signing identity.

When changing an editor, run `sh scripts/check-editors.sh` with Node.js and npm. This separate CI step rebuilds both editors in a temporary directory using their lockfiles and compares the HTML and notices byte for byte. See the [Monaco](../Build/Monaco/README.md) and [Markdown](../Build/Markdown/README.md) instructions to regenerate changed resources. Normal app builds use the checked-in resources directly.

## Build the application

1. Install full Xcode. In **Xcode → Settings → Components** install the Metal Toolchain. See [Apple's component guide](https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components).
2. Install [Zig 0.17.0](https://ziglang.org/download/). Put it on `PATH` or set `NOMOO_ZIG` to the executable. The [engine pins](../scripts/ghostty-version.sh) include the Apple Silicon archive digest.
3. Select the developer directory for this shell, check the tools and build.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
sh scripts/package.sh --check-dev
sh scripts/package.sh --standard
open .build/releases/Nomoo-latest-dev/Nomoo.app
```

The development preflight checks the source files, Xcode, Metal and the pinned Zig executable without downloading dependencies or requiring signing credentials. Run `sh scripts/resolve-zig.sh` to print the Zig path. The build checks out a pinned Ghostty revision in `.build/upstream/`, compiles the native framework and shaders, builds the Xcode app and installs the CLI inside it. It verifies the signature and resources after unpacking the ZIP. The stable development path moves only after these checks pass. Use the [packaging guide](Packaging.md) for experimental builds with a separately sourced framework.

To work in Xcode, first run `sh scripts/build-upstream-ghosttykit.sh` and then open `Nomoo.xcodeproj`. Select the shared Nomoo scheme. The shared scheme builds the locked SwiftPM CLI for the active configuration and embeds it in the app, including during Debug runs. Both configurations run as Nomoo Dev. For a packaged build, start the app and run these commands in an external shell.

```sh
cli=.build/releases/Nomoo-latest-dev/Nomoo.app/Contents/Helpers/nomoo
"$cli" --version
"$cli" workspace list --json
```

You can run **Nomoo Dev** alongside the release build of **Nomoo**. Xcode and packages built with `--standard`, `--preview` or `--upstream-candidate` all use the same [development directories](CONFIGURATION.md#data-locations). Quit the previous development build before switching to another one. If you previously used a development build that shared the release directories, see [upgrading](CONFIGURATION.md#upgrading).

For automated checks, use the [isolated test entry points](../Tests/README.md). For example, `swift Tests/StartupFocus.swift --open-folder` opens a fresh instance with a temporary workspace and socket. Run it on an unlocked Mac.

## Where to make a change

| Area | Entry points | Invariant |
| --- | --- | --- |
| Windows and layout | [Application](../Sources/NomooApplication.swift), [window](../Sources/WorkspaceWindow.swift), [state](../Sources/WorkspaceState.swift) | A Workspace contains Desks. Each Desk arranges its Tabs in panes. Moving a Tab keeps its identity. |
| Terminal | [Engine](../Sources/TerminalEngine.swift), [view](../Sources/TerminalView.swift), [shutdown](../Sources/TerminalShutdown.swift) | Focus, visibility and process lifetime are separate. Hidden terminals continue to run. |
| Files | [Loading](../Sources/FileLoading.swift), [document](../Sources/DocumentPane.swift), [Monaco](../Sources/MonacoHost.swift) | Keep pending edits safe when switching panes, saving or closing. |
| Commands | [CLI](../CLI/Commands), [shared types](../CLI/Shared), [core](../Sources/NomooCore.swift) | Scripts call the CLI. The IPC transport is private. UI and automation share selection and lifecycle rules. |
| Persistence | [Checkpoints](../Sources/WorkspaceCheckpoints.swift), [persistence](../Sources/WorkspacePersistence.swift), [store](../Sources/WorkspaceStore.swift) | Restoring a workspace restores context. Never replay a previously running command. |
| Settings | [Configuration](../Sources/ApplicationConfiguration.swift), [schemas](schemas), [shortcuts](../Sources/FileEditorPreferences.swift) | Validate edits before changing live settings. Keep menus, keyboard hints and CLI output consistent. |

### Terminal sessions and recovery

A terminal Tab owns its Ghostty surface. AppKit passes input, focus, visibility and pixel size to GhosttyKit. Hiding a Desk can stop drawing while its PTYs continue to run. Moving a Tab keeps its session. At launch, Nomoo loads its own [terminal defaults](../Sources/m0.ghostty) independently of the user's Ghostty configuration.

Workspace files are replaced atomically one at a time. Preserve the following order when changing [checkpoint handling](../Sources/WorkspaceCheckpoints.swift) or [recovery](../Sources/WorkspacePersistence.swift).

1. To archive, capture output if enabled, save the current active layout, write the archive, then remove the Workspace from the active layout.
2. To reopen, save the new active layout before cleaning up the archive. If an interruption leaves both copies, the active Workspace ID takes precedence. Keep history files until no saved layout references them.
3. When closing one window, save its layout and archives before stopping its sessions. Refresh archived output if enabled, then save the remaining windows before releasing the views. Active Workspaces in the closed window are discarded.
4. On [quit](../Sources/ApplicationTermination.swift), save the layout before stopping jobs. When output saving is enabled, capture each terminal before and after shutdown to include any TUI exit instructions. Finish each write before capturing the next terminal to bound memory use. Retry only failed final writes to avoid interrupting jobs twice.
5. On restart, [TerminalView](../Sources/TerminalView.swift) keeps the previous snapshot until it receives the end-of-replay marker. A partial or failed replay must never replace the last complete snapshot.

### Brand assets

Use **Nomoo** for the product name, lowercase **nomoo** for the wordmark and CLI, and `NOMOO_` for environment variables. Preserve the five silver facets, even frosted black background and spacing of the [Obsidian Glass master](../brand/Nomoo-Obsidian-Glass.png).

To regenerate the app icon, run `sh brand/export.sh` from the repository root. Review [the PNG](../brand/Nomoo-Icon.png) and all ten images in the [icon set](../brand/AppIcon.appiconset), especially the transparent edges and the silhouette at small sizes. [The icon build script](../scripts/build-icon.sh) packages them as ICNS. The [transparent mark](../brand/Nomoo-Mark.svg) and [simplified vector icon](../brand/Nomoo-Icon.svg) are separate artwork.

## Updating the documentation

Start with the [documentation index](README.md). English is the primary language. Keep English pages in their existing locations and place Simplified Chinese translations in `docs/zh-CN/`. For example, pair `docs/CLI.md` with `docs/zh-CN/CLI.md`. The Chinese project home is `README.md` in that directory and its documentation index is `INDEX.md`. Update both versions together, especially supported systems, build commands and the first example. Link each page to its translation and keep other local links in the reader’s language. Put detailed settings and command syntax in the relevant reference page and link to it from the guides.

Keep private notes and measurements in `docs/local/`. Run `sh scripts/ci.sh --static` to check links before sending a patch. In a Git checkout, the checker includes new files and rejects links to ignored files even when they exist on your machine.

## Continuous integration

[CI](../.github/workflows/ci.yml) runs the same checks for pull requests, pushes to `main` and manual runs. The [release workflow](releases/README.md) reuses CI on new version tags. It then builds the macOS app and checks the packaged CLI. The GhosttyKit cache key includes the runner architecture, Xcode, SDK and pinned build scripts. A cache miss requires network access to the upstream sources, Zig and Apple toolchain components. Development archives are retained for seven days on non-PR runs. They use ad hoc signatures.

Use the [test guide](../Tests/README.md) to select focused UI checks for your change. Report any missing coverage, especially real input methods, VoiceOver, foreground activation and multi-display behavior. See [Contributing](../CONTRIBUTING.md) for review expectations.
