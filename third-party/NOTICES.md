# Nomoo distribution notices

The packaged application places the files below in `Contents/Resources`. Nomoo's own license is in `Nomoo-LICENSE.txt`. Each third-party component retains its own notices and terms.

## Terminal

- [Ghostty](https://github.com/ghostty-org/ghostty) — `Ghostty-LICENSE`. See `BuildInfo.txt` for the build channel, source revision and archive digest.
- Packages built against the pinned Ghostty 1.4.0 revision include `Ghostty-Third-Party/README.md`, the engine and font notices and their checksums. The matching arm64 candidate also includes `Ghostty-Third-Party/Audited-Arm64-Candidate.md`. Other engine builds require their own inventory.

## CLI

The `nomoo` executable uses [Swift Argument Parser](https://github.com/apple/swift-argument-parser). The release contains `Swift-Argument-Parser-LICENSE.txt` from the resolved checkout and `CLI-Package.resolved` with the exact dependency versions and revisions.

## Local editors

- `NomooMarkdown.html` includes [Milkdown](https://github.com/Milkdown/milkdown) 7.26.1. `MarkdownNotices.txt` identifies the packages included by the bundler and reproduces their notices.
- `NomooCode.html` includes [Monaco Editor](https://github.com/microsoft/monaco-editor) 0.56.0. `MonacoNotices.txt` includes the Monaco license and third-party notices together with the licenses for [marked](https://github.com/markedjs/marked) 14.0.0 and [DOMPurify](https://github.com/cure53/DOMPurify) 3.4.8.

### Codicons

The Monaco editor embeds the unmodified Codicons icon font by Microsoft and contributors as a data URL. [Microsoft's Codicons project](https://github.com/microsoft/vscode-codicons#license) identifies [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) for content and MIT for code. See `Codicons-LICENSE.txt` and `Codicons-LICENSE-CODE.txt`, including the Git Logo credit to Jason Long under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/).

The font bytes match `dist/codicon.ttf` from [@vscode/codicons 0.0.46-21](https://registry.npmjs.org/@vscode/codicons/-/codicons-0.0.46-21.tgz) (font version 1.15), pinned in the [VS Code lockfile](https://github.com/microsoft/vscode/blob/f487add297079a02eb836810185b165e50cadabc/package-lock.json#L3639-L3644) for Monaco's source revision. The two notice texts are from that package with formatting whitespace normalized.

Font SHA-256: `cc2472e239e17062e7760af87f8f5997720cc0d94aa014a615c418baaf6333a8`.
