# Contributing to Nomoo

English · [简体中文](docs/zh-CN/CONTRIBUTING.md) · [Documentation](docs/README.md)

Reports, fixes, translations and documentation improvements are welcome in English or Chinese.

## Start with the task

For a bug, describe the smallest sequence that reproduces it. Include what you expected, what happened and your environment. **Help → Copy Diagnostics** provides the build, macOS version and CPU architecture. When focus or layout matters, tell us which Desk, pane and Tab were active.

For a feature, describe a task you repeat and the step Nomoo could save. Please discuss changes to the CLI contract, storage format or long-term dependencies before investing in a large patch.

Keep sensitive information out of public issues, screenshots and pull requests. Use the [security policy](SECURITY.md) to report a suspected vulnerability.

## Product scope

Nomoo is a native macOS terminal for people who run coding agents alongside shells and other command-line tools. Focus on the steps people repeat across sessions, such as finding the right pane, following a file reference or returning to a finished task.

- Keep agents in their own terminal processes with their existing configuration and approval flows. Use the local CLI for automation.
- Keep common actions close to the terminal. For complex work, open the file, directory or line in the user's preferred tool.
- Preserve input, scrollback and running jobs when a Desk is hidden. Measure resource costs across multiple Workspaces.
- Keep the app local and free of accounts, telemetry, subscriptions and hosted services.

## Work locally

1. Create a branch for one change. See the [development guide](docs/DEVELOPMENT.md) for the macOS toolchain and build steps.
2. Make the smallest change that solves the problem. Keep unrelated formatting and dependency updates separate.
3. Run `sh scripts/ci.sh` from the repository root and choose the relevant checks from the [test guide](Tests/README.md). Use disposable workspaces, sockets and files for interactive tests. Leave personal shells, agent sessions and other terminal apps untouched.
4. In the pull request, explain how to reproduce the original behavior, what changed, what you tested and what still needs checking.

## Review by area

| Area | What to check |
| --- | --- |
| Terminal | Check input, focus, output and process lifetime across Tab and Desk switches. Preserve scrollback and background jobs. |
| UI | Follow the [design guide](docs/DESIGN.md). Check the rendered interface, keyboard navigation and focus restoration. Update English and Simplified Chinese strings together. |
| Automation | Reuse the shared core. Keep explicit targets, errors, exit codes and [documented CLI output](docs/CLI.md) consistent. |
| Performance | Describe the workload and compare equivalent runs. Separate measured results from estimates and account for idle costs. |
| Dependencies | Explain the benefit, impact on startup, memory and package size, and update [third-party notices](third-party/NOTICES.md) when applicable. |

Update the relevant English and Chinese documentation when behavior changes. Nomoo's own code uses the [MIT license](LICENSE). Retain upstream attribution when contributing third-party material.
