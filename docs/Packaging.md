# Building, distributing and maintaining Nomoo

English · [简体中文](zh-CN/Packaging.md) · [Documentation](README.md)

[Development guide](DEVELOPMENT.md) · [Signing and releasing on GitHub](RELEASING.md) · [Routine tests](../Tests/README.md)

## Installing Nomoo

On an Apple Silicon Mac running macOS 14 or later, open [Releases](https://github.com/Yunie9/Nomoo/releases) and expand **Assets** for the version you want. If you only see **Source code** archives, follow the [source build](#standard-xcode-build) below.

1. Download the `Nomoo-…-arm64.zip` app and its matching `.zip.sha256` file into an empty folder. Keep their original names.
2. In Terminal, change to that folder and run `shasum -a 256 -c Nomoo-*-arm64.zip.sha256`. Proceed only if the expected ZIP is listed with `OK`.
3. Unzip the archive, drag **Nomoo.app** into **Applications** and open it from there. If replacing a previous copy, [back up your data first](#upgrading-rolling-back-and-uninstalling).

**First launch.** Ad-hoc builds have no Apple notarization or verified publisher identity. A checksum checks the download against the published file. If macOS blocks launch, review [Apple’s guidance](https://support.apple.com/en-us/102445). Only if you trust the source and have verified the file, use **System Settings → Privacy & Security → Open Anyway** if available. Keep Gatekeeper enabled.

## Standard Xcode build

Nomoo targets macOS 14 or later. The standard build requires full Xcode with Swift 6, the Metal Toolchain, Python 3.9 or later and Zig 0.17.0. You can set `DEVELOPER_DIR` and `NOMOO_ZIG` for a single command without changing your system defaults. The first build downloads the pinned Ghostty source, Zig dependencies and SwiftPM dependencies. The repository includes the generated editor assets, so packaging works without Node.js.

```sh
sh scripts/package.sh --standard
open .build/releases/Nomoo-latest-dev/Nomoo.app
```

If your Mac uses Command Line Tools by default, run these checks in a subshell to verify Xcode and the shader tools without changing the system setting. To build, prefix the packaging command with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. If you already have GhosttyKit but lack the Metal Toolchain, try a [candidate build](#comparison-and-candidate-builds) to test the app first.

```sh
(
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  sh scripts/package.sh --check-dev
)
```

The standard build compiles the shaders and GhosttyKit from the pinned Ghostty 1.4.0 commit. It keeps Zig dependencies in `.build/upstream/zig-cache-<zig-version>/`, separate from local shader experiments. The first standard build may download dependencies even if you already built a candidate.

To debug in Xcode, run `sh scripts/build-upstream-ghosttykit.sh`, open [Nomoo.xcodeproj](../Nomoo.xcodeproj) and run the shared Nomoo scheme. Both Debug and Release build and embed the CLI using SwiftPM.

Development CI reuses a cached framework only when the Xcode, SDK and build script fingerprint and the framework file digests match. A failed check triggers a fresh build. Release builds always compile GhosttyKit from source.

## App identity and versions

[Info.plist](../Sources/Info.plist) defines the app version, build number and engine version. Increment `CFBundleVersion` for each build you distribute externally. Update the three-part `CFBundleShortVersionString` for each new release. The packaging script checks the app and CLI versions in the archive. A standalone SwiftPM build of the CLI has no associated app, so `--version` prints `development`.

| App | Bundle ID | Build | Output in `.build/releases/` |
|---|---|---|---|
| Nomoo Dev | `dev.nomoo.preview` | `--standard`, `--preview`, `--upstream-candidate` | `Nomoo-latest-dev/Nomoo.app` |
| Nomoo | `dev.nomoo.app` | `--release` | Versioned `Nomoo-version-build-architecture.zip` inside the release directory |

Nomoo Dev and Nomoo can run together with [separate configuration and session data](CONFIGURATION.md#data-locations). Each package contains a CLI at `Contents/Helpers/nomoo`. Use the full path to the intended helper from an external shell. Packaging a release leaves the Nomoo Dev link in place.

By default, the Help menu links to the project home, releases and issue tracker for [Yunie9/Nomoo](https://github.com/Yunie9/Nomoo). Forks can set `NOMOO_PROJECT_URL` to the HTTPS root URL of their GitHub repository at packaging time. For a local development build, explicitly set it to an empty string to show offline instructions. Copied diagnostics contain only the version, build number, channel, OS version and CPU architecture. Review them before sharing. The app sends nothing automatically.

## Packaging a release

From a clean release checkout with Xcode and Metal, run `sh scripts/package.sh --check-release`, then `sh scripts/package.sh --release`. The default `NOMOO_RELEASE_SIGNING=adhoc` signs the CLI and app locally, verifies both after extraction and records the mode in `BuildInfo.txt`. It uses no Apple credentials and leaves Nomoo Dev untouched.

For optional Apple notarization, export `NOMOO_RELEASE_SIGNING=developer-id` before both commands. Set `NOMOO_SIGN_IDENTITY` to the full Developer ID Application identity and `NOMOO_NOTARY_PROFILE` to a notarytool profile. Dedicated keychains can be selected with `NOMOO_SIGN_KEYCHAIN` and `NOMOO_NOTARY_KEYCHAIN`. Only this mode submits the app to Apple, staples the ticket and checks Gatekeeper. A failed submission stops packaging.

Manually review the fonts, engine and notices in the final package. Download the ZIP from the actual download URL, keep the quarantine attribute and drag the app into Applications in a clean user account. Test first launch, notification permissions, opening files from Finder, the CLI, upgrades, restoring after quit and rollback. Publish the download for that architecture only after these checks pass.

## Upgrading, rolling back and uninstalling

- If an older development build used the release directories, follow the [upgrade instructions](CONFIGURATION.md#upgrading) first. The new development build leaves those directories intact.
- Quit the app you plan to upgrade and back up [its settings and session data](CONFIGURATION.md#data-locations). Keep the backups secure because they may contain private output. Replace the app manually, launch it, confirm that your Workspaces return and run `nomoo workspace list --json` with the bundled CLI. If you created a CLI link for an external shell, check that it points to `Contents/Helpers/nomoo` in the current app.
- To roll back, quit fully, save a separate copy of the newer data, then restore the older app and both directories from the same point in time. Keep the older version from overwriting the newer state. Restoring a Workspace does not restart programs you ran previously.
- Removing just the app leaves settings and session data in place. To remove only terminal output, choose **Settings → General → Privacy → Clear Saved Output…**. This keeps shell history. To uninstall completely, quit the app, review and remove only that app's two directories and any launch links you created for it. Leave system shell history and other terminals' settings intact.

## Comparison and candidate builds

Use the [standard Xcode build](#standard-xcode-build) for everyday work. The following two modes let developers test separate engine builds. Neither is suitable for distribution. The `--preview` mode downloads a pinned GhosttyKit build for comparison and verifies its SHA-256 digest.

```sh
sh scripts/package.sh --preview
```

If you have already built GhosttyKit from upstream source, supply the framework path and the source commit recorded for that build to create a separate upstream candidate package. The build record includes the digest of the static library actually linked.

```sh
NOMOO_GHOSTTYKIT=/absolute/path/to/GhosttyKit.xcframework \
NOMOO_GHOSTTY_SOURCE_COMMIT=83fb95624b0439ee660c2679b43b38c8b63769cd \
sh scripts/package.sh --upstream-candidate
```

The [arm64 candidate experiment](../scripts/build-upstream-experiment.py) uses the Metal library from a verified Ghostty 1.4.0 installation. Its [audit](../third-party/Ghostty-1.4.0-arm64-candidate-audit.md) applies only to the matching archive. A successful candidate build leaves the standard Metal compilation path untested.

## Artifacts and verification

Local packaging creates a separate directory under `.build/releases/` containing `Nomoo.app`, a ZIP, a checksum file and `BuildInfo.txt`. The package targets the build Mac's architecture and uses an ad hoc signature. Before signing, the packager verifies the app identity, Finder service, executable architectures, build manifest and resources. It tests the signed CLI's help and version, then extracts the ZIP and checks the signature and contents again. It updates `Nomoo-latest-dev` only after all checks pass.

| Path relative to `Contents/Resources` | Source and checks |
|---|---|
| `m0.ghostty`, `history.sh`, `Nomoo.icns`, `*.lproj` | Compare terminal defaults, the history fixture, and English and Chinese strings with the source files. Check the icon container. |
| `Nomoo-LICENSE.txt`, `ThirdPartyNotices.md` | Compare byte for byte with the repository [LICENSE](../LICENSE) and [third-party index](../third-party/NOTICES.md). |
| `CLI-Package.resolved`, `Swift-Argument-Parser-LICENSE.txt` | Compare with the [SwiftPM lockfile](../CLI/Package.resolved) and the original license from the corresponding checkout. |
| `NomooCode.html`, `MonacoNotices.txt`, `Codicons-LICENSE*.txt` | Verify the offline [Monaco assets](../Build/Monaco/README.md) and notices. The [Microsoft Codicons](https://github.com/microsoft/vscode-codicons#license) icon font includes separate content and code licenses. See the third-party index for the font source and hash. |
| `NomooMarkdown.html`, `MarkdownNotices.txt` | Verify the offline [Milkdown assets](../Build/Markdown/README.md) and notices for the bundled modules. |
| `Ghostty-LICENSE`, `Ghostty-Third-Party/` | Check the Ghostty license in every package. For the pinned upstream version, also verify the engine and font notice inventory. An arm64 candidate matching the archive digest and build conditions includes the [audit record](../third-party/Ghostty-1.4.0-arm64-candidate-audit.md). |

Before public distribution, review the libraries actually linked, icon glyph attribution and trademarks, signatures and any notarization. The [Nerd Fonts 3.4.0 audit](https://github.com/ryanoasis/nerd-fonts/blob/v3.4.0/license-audit.md) lists Font Logos as Unlicensed. After verifying the font version, the project added the [original Font Logos 1.3.0 license](../third-party/ghostty-1.4.0/FontLogos-LICENSE.txt). See the [Ghostty third-party inventory](../third-party/ghostty-1.4.0/README.md) for sources and the scope of verification. A build marked `ghostty.notice_scope=base-license` lacks a matching full inventory for its engine. Use it only for local comparisons.

Run the [archive verifier](../scripts/verify-package.py) from the matching source checkout. Keep the ZIP, `.zip.sha256` and `BuildInfo.txt` together. It never runs an executable from the archive. Developer ID checks also use Stapler and Gatekeeper.

```sh
python3 -I scripts/verify-package.py .build/releases/Nomoo-latest-dev/*.zip
```

### Verifying a clean checkout

Once the release commit is ready, create a separate checkout from the repository root. This keeps uncommitted files and old `.build` artifacts from masking missing dependencies. These commands use the committed HEAD and exclude uncommitted changes in your working tree.

```sh
scratch=$(mktemp -d)
git clone --local --no-hardlinks . "$scratch/nomoo"
(cd "$scratch/nomoo" && sh scripts/package.sh --standard)
```

If you have only a prebuilt GhosttyKit, you can run the upstream candidate command in the separate checkout with the framework's absolute path. This checks the app, CLI, offline resources and packaging process. Verify the standard Xcode build and the engine build from source separately. For exported source trees without `.git`, the build record uses `nomoo.source.head=unavailable`.

When changing engine versions, manually review the inventory and upstream dependencies first. Then update the [engine version pin](../scripts/ghostty-version.sh), the app's `NomooGhosttyVersion` and the corresponding digests in the packaging script. After revising notices for the current pinned version, run `LC_ALL=C shasum -U -a 256 *.txt *.md > SHA256SUMS` in `third-party/ghostty-1.4.0`. This normalizes line endings to prevent false mismatches after checkout. When upgrading an editor, use the generation scripts linked in the table to update the HTML and notices together, then review the embedded fonts.

### Testing the bundled CLI and notifications

Start the app you want to verify. In an external shell, open the directory containing that `Nomoo.app` and check that its bundled CLI lists the expected Workspaces.

```sh
Nomoo.app/Contents/Helpers/nomoo workspace list --json
```

Next, run this command in Nomoo terminal A and switch to B within five seconds. Check that typing in B continues uninterrupted, A shows an unread marker and the default **⇧⌘U** shortcut takes you back to A. If macOS notifications are allowed, also test clicking the banner.

```sh
sleep 5 && "$NOMOO_CLI_PATH" --api 2 notify --kind done --title "Tests complete"
```

In a Nomoo terminal, the CLI uses the caller's `NOMOO_TAB_ID` to identify the source. From outside Nomoo, pass the full Tab ID with `--tab`. A Pane ID identifies a layout region and cannot replace a Tab ID.

The [CLI](CLI.md) is the only supported interface for programmatic access. Internal connection parameters and addresses may change without compatibility guarantees. Tests use isolated instances and private connections. See the [testing guide](../Tests/README.md) and [notifications and status](NOTIFICATIONS.md).
