# Releasing Nomoo

English · [简体中文](zh-CN/RELEASING.md) · [Documentation](README.md)

[Developer setup](DEVELOPMENT.md) · [Packaging](Packaging.md) · [Changelog](../CHANGELOG.md) · [Third-party notices](../third-party/NOTICES.md)

Start with [release notes and commands](releases/README.md). New version tags trigger the [release workflow](../.github/workflows/release.yml). Source previews publish automatically after CI. Stable versions await manual publication. Signing is optional and applies only to app downloads.

## Configure the repository once

- Set `main` as the default branch. After the first green run, require **Source and CLI** and **Apple Silicon build** for merges. Protect `v*` tags from unreviewed creation, updates and deletion.
- Enable [private vulnerability reporting](https://docs.github.com/en/code-security/security-advisories/working-with-repository-security-advisories/configuring-private-vulnerability-reporting-for-a-repository) and check the [security policy](../SECURITY.md).
- Create a [GitHub environment](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments) named `release`. Restrict deployment to protected `v*` tags and require a reviewer where supported. Review the exact tagged commit, including packaging scripts, before approving a signing run. Keep signing material out of repository-wide secrets.
- In this environment set the variable `NOMOO_SIGN_IDENTITY` to the full Developer ID Application identity name. Provide the five environment secrets below. Never add the exported files to Git.

| Secret | Contents |
| --- | --- |
| `NOMOO_P12_BASE64` | Base64 of the Developer ID Application certificate and private key exported together as PKCS#12 |
| `NOMOO_P12_PASSWORD` | Export password |
| `NOMOO_ASC_KEY_BASE64` | Base64 of the App Store Connect team API private key file |
| `NOMOO_ASC_KEY_ID` | Key ID |
| `NOMOO_ASC_ISSUER_ID` | Team issuer ID |

The hosted Mac compiles the engine, application and CLI before the workflow passes credentials to the [signing helper](../scripts/ci-release.sh). The helper explicitly selects its temporary keychain for signing and notarization and removes it on exit. If notarization fails, save the submission ID printed by the packager when Apple returns one. The [packaging checks](../scripts/finish-package.sh) reject a changed source tree or mismatched build manifest. Only the final publication job requests write access to releases. Development builds do not use signing credentials.

## Prepare a version

Before signing, verify that the release team controls the bundle identifier `dev.nomoo.app`. A local build uses `dev.nomoo.preview` and cannot establish this. Review the fonts, icon glyphs and trademark attributions in the final package against the [bundled notices](../third-party/NOTICES.md).

1. After configuring signing, set the repository variable `NOMOO_RELEASE_BINARY=true` before pushing the tag. After CI, the signing job rebuilds the verified commit without the development engine cache. Review before approving the environment deployment because prereleases publish automatically after signing, notarization and asset verification.
2. Review Apple's [notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution/) result, stapled ticket, Gatekeeper assessment and unpacked application. The workflow rechecks the original tag object before signing and before publication. It takes the ZIP from this run's staging directory and compares its digest with the signing job output. The embedded and external manifests must agree with each other and match the tagged commit.
3. Download the three release assets into one folder. From the tagged checkout, run `python3 -I scripts/verify-package.py /path/to/downloads/Nomoo-*.zip`. Then install on a clean account and test launch, Finder, the bundled CLI, notifications, upgrading with existing workspaces and rollback. Review the English notes and Chinese link and prerelease flag. Publish stable drafts manually after approval.

For a local release, configure `NOMOO_SIGN_IDENTITY` and `NOMOO_NOTARY_PROFILE` as described in [the packaging guide](Packaging.md). Run `sh scripts/package.sh --check-release` first. This local preflight does not contact Apple. Running `sh scripts/package.sh --release` submits the signed app to Apple and creates local release artifacts. It leaves the development launcher unchanged.
