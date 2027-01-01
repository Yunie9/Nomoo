# Workspace folders and automatic titles

English · [简体中文](zh-CN/WORKSPACE-ROOT.md) · [Documentation](README.md)

[User guide](USAGE.md) · [CLI](CLI.md) · [IDs and caller context](CLI-CORE.md)

**Choosing a Workspace folder is optional.** Run a frontend project and a backend project in the same Workspace, with each terminal in its own working directory. A Desk organizes one screen of Tabs and panes and has no directory setting.

| Directory | How Nomoo chooses it | Where Nomoo uses it |
| --- | --- | --- |
| Current directory | The terminal’s working directory, an open document’s parent folder or the folder being browsed in Files | Directory inheritance, relative paths and the starting point for file searches |
| Fixed Workspace root | A folder you select and save with the Workspace | First terminal on a new Desk, fallback for relative paths, search scope and automatic titles |
| Automatic Workspace root | Inferred from Tabs across all Desks when no folder is fixed | Workspace context queries, search scope and automatic titles |

Several Workspaces can share the same folder. Associating a folder leaves other paths accessible and preserves the IDs of Tabs, Desks and Workspaces.

## Set or remove a root

- Press **⇧⌘N** to create a Workspace without choosing a folder. **⌃⌘O** creates a Workspace from a folder and sets that folder as its fixed root.
- Right-click the Workspace in the sidebar and choose **Set Root Directory…** or **Change Root Directory…**. Press **⌃⇧⌘O** to do this for the current Workspace.
- **Use Current Directory** uses the focused Tab's folder on the last selected Desk of the target Workspace. Hover to inspect the path. The item is disabled when the directory is unavailable.
- **Show Root in Finder** reveals the associated folder. **Remove Root Directory Association** returns to automatic detection and leaves files intact.

Changing a root never sends `cd` to a running shell or restarts a job. Manual titles stay in place and automatic titles update. Fixed paths survive archiving and restarting. If a folder moves or becomes inaccessible, a question mark appears on the sidebar folder icon. Choose the new location or remove the association.

## Understand an automatic result

Right-click the Workspace and choose **Explain Workspace Directory…** or run these commands in a Nomoo terminal.

```sh
nomoo workspace root self
nomoo workspace root self --explain
nomoo workspace root self --json
```

The first command prints only the path and prints nothing if there is no result. The second explains how Nomoo chose it. The third returns the `mode`, `root`, `reason`, `source`, input `directories`, detected `projects` and project `markers` for scripts. With no target, Nomoo uses the caller's Workspace inside Nomoo and the focused Workspace outside it.

The [directory resolver](../CLI/Shared/WorkspaceRootResolver.swift) follows these steps in order. The same paths and filesystem structure produce the same result.

1. Return a fixed path immediately, even if temporarily unavailable. Check access separately.
2. Collect working directories from all terminals in the Workspace, falling back to each Tab's saved directory if needed. Remove inaccessible folders and duplicates, then sort the paths. Use folders containing open files only if there are no usable terminal directories. Focus, duplicate Tabs and opening order do not affect the result.
3. Walk up from each input directory to the nearest `.git` entry, including a Git worktree's `.git` file. Stop before checking the home directory or filesystem root. If no Git repository is found, use the nearest project marker. At the same level, priority is `Package.swift`, `Cargo.toml`, `go.mod`, `settings.gradle`, `settings.gradle.kts`, `pom.xml`, `package.json`, then `pyproject.toml`. With no marker, keep the input directory.
4. Compare path components to find the nearest common ancestor of the project directories. Reject overly broad results such as the entire home directory.

| `reason` | Meaning |
| --- | --- |
| `fixed` | A user-selected root |
| `shared_project_root` | All usable inputs belong to the same marked project |
| `directory` | One directory with no project marker |
| `common_ancestor` | Multiple directories have a usable common ancestor |
| `no_directories` | No usable directories. `root` is `null`. |
| `too_broad` | The shared directory is too broad, such as `/`, `/Users`, the home directory or the temporary directory root. `root` is `null`. |

For example, two terminals are in `~/work/shop/api` and `~/work/shop/web`. If only `shop` contains `.git`, both belong to one project and the reason is `shared_project_root`. If `api` and `web` each have their own `.git`, the result is still `shop` but the reason becomes `common_ancestor`.

## Starting directories and file search

A Files tab tracks its browsing folder for directory inheritance and layout export. Browsing another folder leaves the Workspace root unchanged. Files and Activity tabs are excluded from automatic root detection.

Automatic roots are used for queries, searches and titles. **Only a fixed root can influence where a new terminal starts.** The table assumes that fixed roots are accessible.

| Action | Directory choice |
| --- | --- |
| Create a Workspace in the UI | Use the selected folder when creating from a folder. Otherwise use the current directory. |
| Create a Desk in the UI | Prefer the fixed root. If absent or unavailable, use the source directory when inheritance is enabled, otherwise the home directory. |
| Create a terminal Tab or split in the UI | Inherit the source Tab's directory when enabled. Otherwise try the fixed root, then the home directory. |
| Create a Workspace or Desk with the CLI | Prefer an explicit `--cwd`, then the new Workspace's specified root or the target Workspace's fixed root, then the CLI working directory. |
| Create a terminal Tab with the CLI | Use `--cwd` or the CLI working directory. |
| Restore a terminal | Leave running sessions alone. When restarting, try the Tab's saved directory, then the fixed root, then the home directory. |

Toggle inheritance in **Settings → General** or edit `workspace.inheritDirectory` in [settings.jsonc](CONFIGURATION.md). An explicitly supplied invalid `--root` or `--cwd` returns an error.

Press **⌘P** to search from the current Tab's project. Without a project marker, the Files panel starts in the current directory. In the file tree, click a folder for details, double-click to expand or collapse it, or press **⌘↓** to browse it as the search scope. When you ⌘-click a relative path in a terminal, Nomoo checks the source terminal's context first, then the fixed root. If the reference falls back to search and an existing directory prefix is recognizable, search starts there.

The scope menu offers the parent, current directory, project, Workspace root and a folder of your choice. Each path appears once. When Nomoo detects multiple projects, you can choose **All Workspace Projects**. Changing the search scope leaves the Workspace root and terminal working directory untouched.

## Use roots in scripts

Run these examples in a Nomoo terminal. The first two commands create Workspaces in the background. The subsequent `self` still refers to the original terminal's Workspace.

```sh
nomoo --api 2 workspace new --root .
nomoo --api 2 workspace new --root . --cwd ./Sources
```

`--root` saves the folder association. `--cwd` sets only the first terminal's starting directory. The second example requires an existing `Sources` folder. Both relative paths resolve from the CLI working directory.

```sh
nomoo --api 2 workspace set self --root .
nomoo --api 2 workspace get self --json
nomoo --api 2 workspace set self --clear-root
```

`--root` and `--clear-root` are mutually exclusive. The `rootDirectory` field in `workspace get` contains only a fixed root and is `null` when none is set. Use `workspace root` to get either a fixed or an automatic result.

A new terminal process receives `NOMOO_WORKSPACE_ROOT` only if a fixed root exists at launch. Existing processes keep their original environment after a root change or Tab move. Query the CLI for current ownership.

## Automatic titles

Manual names take priority. Right-click an item or open the rename dialog and choose **Use Automatic Title**. You can also clear the name and confirm, or use the CLI.

```sh
nomoo workspace set self --auto-title
nomoo desk set self --auto-title
nomoo tab set self --auto-title
```

The title mode in **Settings → General** corresponds to `workspace.titleMode`. The default **Program or folder** mode uses the following priorities.

- **Workspace** uses the last component of the fixed root, then the inferred project or common folder name. Without a usable result, it falls back to “Workspace N”.
- **Desk** looks in layout order for a manually named terminal, then a recognized Codex or OpenCode name, then the first terminal's directory name. With only files, it uses the first file Tab's title. Changing focus leaves that order unchanged.
- **Tab** uses a shortened terminal-reported title or a directory name. A file Tab uses its filename.

**Folder** mode skips program and task names. **Terminal** mode keeps fixed Workspace folder names and numbers the remaining automatically named Workspaces and Desks. Duplicate automatic names among siblings receive a numeric suffix.
