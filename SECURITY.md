# Security policy

English · [简体中文](docs/zh-CN/SECURITY.md) · [Documentation](docs/README.md)

**Keep vulnerability details out of public issues and pull requests.**

## Report a vulnerability

1. On the project's GitHub page, open **Security**. If **Report a vulnerability** is available, use [GitHub's private reporting form](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/report-privately).
2. If that option is unavailable, open a blank issue asking only for a private contact. A suitable title is “How can I contact the maintainers privately?” Wait for a private channel before sharing details.
3. In private, include the affected version or commit, macOS version, expected behavior, observed impact and the smallest reproduction you can provide using synthetic data. Mention any nondefault settings needed to reproduce the problem.

**Help → Copy Diagnostics** contains build and platform information. Review it before sharing. Never attach full shell history, saved terminal output, workspace snapshots, environment dumps, private keys, tokens, configuration directories or agent transcripts. Check screenshots for paths, hostnames, notifications and other tabs.

## Local privacy controls

Report issues in released builds or the current source tree. Specify whether you used Nomoo or Nomoo Dev. Each app has its own [settings and data](docs/CONFIGURATION.md#data-locations).

- **Terminal automation** is enabled by default. Programs running under your macOS account can use the CLI to read terminal output, send input and run commands. Turn off **Settings → General → Privacy → Allow CLI access to terminals** to disable the [terminal commands](docs/CLI-TERMINAL.md). Workspace, layout and notification commands remain available. The switch does not isolate other programs running under your account.
- **Saved terminal output** is enabled by default. Disabling it stops future saves. Use **Clear Saved Output** to remove existing snapshots. Shell command history is managed separately. Protect backups of the [session directories](docs/CONFIGURATION.md#data-locations) for both Nomoo and Nomoo Dev. Check the privacy settings in each app separately.
- **External commands** for file opening and formatting run locally. Review commands before adding them to [your configuration](docs/CONFIGURATION.md).
