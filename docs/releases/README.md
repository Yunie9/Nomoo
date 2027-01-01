# Release notes

English · [简体中文](README.zh-CN.md) · [Changelog](../../CHANGELOG.md) · [Signing and distribution](../RELEASING.md)

Each directory is named after a Git tag, including the leading `v`. GitHub displays the contents of `en.md` verbatim. Its first line takes readers to the Simplified Chinese edition.

| Version | English | 简体中文 |
| --- | --- | --- |
| v0.1.1 | [Tab moves and file tools](v0.1.1/en.md) | [标签移动与文件工具](v0.1.1/zh-CN.md) |
| v0.1.0 | [First stable release](v0.1.0/en.md) | [首个正式版](v0.1.0/zh-CN.md) |
| v0.1.0-alpha.1 | [First source preview](v0.1.0-alpha.1/en.md) | [首个源码预览版](v0.1.0-alpha.1/zh-CN.md) |

The first stable release is `v0.1.0`. Before `v1.0.0`, patch releases can include new features. From `v1.0.0` onward, reserve patch releases for bug fixes. The release script requires a version higher than the highest valid release tag on origin.

## Prepare a release

Fetch tags in a full clone and generate a draft for the next version. For example, for a patch release run

```sh
git fetch origin --tags
./scripts/release.sh 0.1.2 --draft-notes
```

The command groups non-merge commits since the previous reachable stable tag and links them in both languages. Prereleases start at the preceding reachable version. It adds entries to both indexes and changelogs and prints commit subjects only in the terminal. Rewrite the list for users, complete the installation, upgrade and changelog sections, then remove `<!-- NOMOO-DRAFT -->` from both notes after review. The command refuses an existing version directory and never commits or pushes.

1. Start on `main` at the same commit as `origin/main`, with an empty staging area. Configure Git push access and a signing key for `git tag -s`. Confirm branch rules allow the atomic push.
2. Review `docs/releases/<tag>/en.md` and `zh-CN.md`, both indexes and both changelogs. Leave these edits unstaged. Commit any other changes separately.
3. Explain what users can do, how to install or build this exact version, and any limitations or upgrade steps. Keep both editions consistent. Use absolute GitHub links pinned to the tag in English.
4. Start the English file with the following line, substituting the new tag in both places. Link back with `[English](en.md)` in Chinese.

```md
[简体中文](https://github.com/Yunie9/Nomoo/blob/v0.1.2/docs/releases/v0.1.2/zh-CN.md)
```

## Run from the repository root

```sh
./scripts/release.sh 0.1.2 --dry-run
./scripts/release.sh 0.1.2
```

The dry run contacts origin and checks the notes, working tree, tag availability and static project checks. It never signs, commits or pushes. The second command updates the app version, increments the build number, commits only release files, signs the tag and pushes main and the tag atomically.

| New tag | After validation, tests and Apple Silicon build |
| --- | --- |
| `vX.Y.Z-alpha.N`, `-beta.N`, `-rc.N` | Automatically publish a prerelease |
| `vX.Y.Z` | Review the draft and click **Publish release** manually |

Stable drafts include an ad-hoc signed ZIP by default. Prereleases default to source only. Leave `NOMOO_RELEASE_BINARY` unset to retain both defaults. See [signing and Homebrew](../RELEASING.md). To change the hosted Apple Silicon runner, set `NOMOO_MACOS_RUNNER` (default `macos-15`, alternative `macos-26`).

## Recovery

- If signing or pushing fails, inspect `git status`, `git log -1` and `git tag -n`. Reuse the local release commit. Sign it if necessary, then retry `git push --atomic origin HEAD:refs/heads/main refs/tags/<tag>` after verifying the refs. If main requires a PR, merge the release files through review and sign the resulting main commit before pushing a fresh tag.
- If a runner is unavailable, retry the failed **Release** jobs in Actions. After changing runner settings, rerun all jobs. Never move a public tag. Fix tagged content in a new version.
- For a source prerelease blocked by runner capacity, choose **Actions → Release → Run workflow** on `main` and enter the existing tag. Recovery checks the latest push CI on main for the exact tagged commit, including source tests, offline editors and licenses, the Apple Silicon build and package verification. Missing or unsuccessful checks block publication. Stable and binary releases require the regular tag workflow.
- The workflow skips an existing release or draft. Inspect partial drafts and verify all expected assets manually before publication. Check the Chinese link and the source revision on the published page.
