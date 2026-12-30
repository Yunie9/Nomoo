# Working on Nomoo

**Reply in the language of the user's question.** Follow any explicit language preference they give. Write project documentation in English and keep the [Simplified Chinese edition](docs/zh-CN/AGENT-GUIDE.md) in sync.

## Product and engineering

- Read the local `docs/CHARTER.md` first if present. In a public checkout, start with the [project overview](README.md) and [development guide](docs/DEVELOPMENT.md).
- Prioritize real terminal input, output, focus and process lifetimes. Run external agents as ordinary CLI tools. Keep chat, ACP, cloud services, remote control, paid tiers, embedded browsers and telemetry out of Nomoo.
- Keep Ghostty pinned, isolate upstream APIs and reuse existing capabilities. Explain the impact of any new long-term dependency on download size, startup and resident memory.
- Read the [design guidelines](docs/DESIGN.md) before changing UI. Reuse shared components and global appearance settings. Apply the section 6 checklist to the affected views in the running app and report unverified interactions.
- Keep changes focused. Avoid unrelated refactoring and whole-file reformatting. Label unverified conclusions as hypotheses and record how to reproduce them.

## Development and verification

- Use **Nomoo Dev** for development. Keep its identity, configuration, workspace data and automation connection separate from the installed release. Never stop personal sessions or overwrite another terminal's, shell's or agent's settings, commands, plugins or sockets. Create disposable sessions for experiments.
- Choose the necessary unit and functional checks from the [testing guide](Tests/README.md). Run archived acceptance suites or performance comparisons only on explicit request. Preserve output, scrollback capacity and running tasks when optimizing.
- After changing the app or CLI, build a [development package](docs/Packaging.md) using `scripts/package.sh` and verify the stable launch path with `open .build/releases/Nomoo-latest-dev/Nomoo.app`.
