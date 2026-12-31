# Releasing Nomoo

English · [简体中文](zh-CN/RELEASING.md) · [Documentation](README.md)

[Developer setup](DEVELOPMENT.md) · [Packaging](Packaging.md) · [Changelog](../CHANGELOG.md) · [Third-party notices](../third-party/NOTICES.md)

Start with [release notes and commands](releases/README.md). New version tags trigger the [release workflow](../.github/workflows/release.yml). Stable tags default to a draft with an ad-hoc signed ZIP. Prereleases default to automatic source-only publication.

## Configure the repository once

- Set `main` as the default branch. After the first green run, require **Source and CLI** and **Apple Silicon build** for merges. Protect `v*` tags from unreviewed creation, updates and deletion.
- Enable [private vulnerability reporting](https://docs.github.com/en/code-security/security-advisories/working-with-repository-security-advisories/configuring-private-vulnerability-reporting-for-a-repository) and check the [security policy](../SECURITY.md).
- Create a [GitHub environment](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments) named `release`. Restrict deployment to protected `v*` tags and require a reviewer where supported. Review the exact tagged commit, including packaging scripts, before approving a signing run. Keep signing material out of repository-wide secrets.
- Leave `NOMOO_RELEASE_BINARY` unset for these defaults. Repository overrides `true` and `false` enable or disable downloads for **all** tags. The default `NOMOO_RELEASE_SIGNING=adhoc` needs no secrets.

### Optional Developer ID signing

Set the repository variable `NOMOO_RELEASE_SIGNING=developer-id` to require notarization. Failure stops the workflow. In this environment set the variable `NOMOO_SIGN_IDENTITY` to the full Developer ID Application identity name. Provide the five environment secrets below. Never add the exported files to Git.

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

1. Confirm the repository overrides before tagging. CI rebuilds the verified commit without the Dev engine cache. Binary prereleases publish automatically after verification.
2. Check `nomoo.signing` in BuildInfo.txt. Only Developer ID builds require the stapled ticket and Gatekeeper assessment. The workflow rechecks the original tag object before signing and before publication. It takes the ZIP from this run's staging directory and compares its digest with the signing job output. The embedded and external manifests must agree with each other and match the tagged commit.
3. Download the three release assets into one folder. From the tagged checkout, run `python3 -I scripts/verify-package.py /path/to/downloads/Nomoo-*.zip`. Then install on a clean account and test launch, Finder, the bundled CLI, notifications, upgrading with existing workspaces and rollback. Review the English notes and Chinese link and prerelease flag. Publish stable drafts manually after approval.

For local builds see [Packaging](Packaging.md).

## Homebrew

For stable Apple Silicon builds, download `nomoo.rb` from the **release-assets** workflow artifact. To reproduce it on the tagged checkout, run `python3 -I scripts/homebrew-cask.py /path/to/downloads > nomoo.rb` with the three matching assets. Compare the URL and SHA-256 against the published ZIP. Only after publication, review and submit it as `Casks/nomoo.rb` in [the Tap](https://github.com/Yunie9/homebrew-tap). The workflow has no Tap write access. Test `brew install --cask yunie9/tap/nomoo` in a clean account. Check both the app and the linked CLI. First-launch restrictions still apply.
