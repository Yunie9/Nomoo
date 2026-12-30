# Ghostty 1.4.0 arm64 candidate archive audit

The inspected Nomoo arm64 candidate linked a static archive built from [Ghostty commit 83fb95624b0439ee660c2679b43b38c8b63769cd](https://github.com/ghostty-org/ghostty/tree/83fb95624b0439ee660c2679b43b38c8b63769cd). The build used Zig 0.17.0 for `aarch64-macos.13.0` with `ReleaseFast`, `app-runtime=none`, `sentry=false`, and `i18n=false`. Its Metal library came from the official macOS release. [Ghostty 1.4.0 release](https://github.com/ghostty-org/ghostty/releases/tag/v1.4.0)

| Input | SHA-256 |
| --- | --- |
| Static archive | `d914e7b5201e700ea4637a6e6f0fe4933d18e5e4af072cf458f2653ce628f319` |
| Metal library | `a9cf891d0c945f744e08adcf492ef59f5135307b1ca6331a6afb5d39d574603b` |
| Official macOS executable used to obtain the Metal library | `4b30ac9b049cdf9eb75b6d8c7764856c2b882de97c688dce8a1b80916b55271b` |

The exact bytes of `JetBrainsMono-Regular.ttf`, `JetBrainsMono[wght].ttf`, `JetBrainsMono-Italic[wght].ttf`, `JetBrainsMonoNoNF-Regular.ttf`, and `SymbolsNerdFont-Regular.ttf` were located in the inspected candidate’s linked executable. Their SFNT name records identify the JetBrains Mono license and Symbols Nerd Font version. The source inventory provides the notice texts and identifies the remaining Nerd Fonts glyph review.

The regular and NoNF inputs are byte-identical. These five source names therefore identify four distinct font payloads. The following hashes refer to the original font files rather than the outer archives.

| Input | SHA-256 |
| --- | --- |
| JetBrains Mono 2.304 regular and Ghostty `src/font/res/JetBrainsMonoNoNF-Regular.ttf` | `a0bf60ef0f83c5ed4d7a75d45838548b1f6873372dfac88f71804491898d138f` |
| JetBrains Mono 2.304 variable | `662a196d58f1183bf2d77428b6d5283fe3f45161ab021bea4036bc98e5cac016` |
| JetBrains Mono 2.304 variable italic | `f115aaa12113718c02ce72864fe6823b87241bc23d3e44cf1220155f861063f2` |
| Symbols Nerd Font 3.4.0 regular | `71db104aa66567d0efe0b98758f9dfc1895573a453fe85fb53d1c38544a55106` |

The Symbols Nerd Font payload maps all 130 code points from U+F300 through U+F381 to nonzero glyph indices in its Unicode and Windows format 12 cmap subtables. The [3.4.0 patcher](https://github.com/ryanoasis/nerd-fonts/blob/v3.4.0/font-patcher#L1063) assigns that range to Font Logos. The [source font](https://github.com/ryanoasis/nerd-fonts/blob/v3.4.0/src/glyphs/font-logos.ttf) has SHA-256 `7f0b055275bb3710afee586519884f3e302ec295a2f4ff4158daacf437c49852` and reports version 1.3.0. A cmap check identifies occupied code points, not the provenance of each outline.

The inspected executable’s symbol table showed FreeType, libpng, zlib, Oniguruma, glslang, SPIRV-Cross, Dear ImGui, Wuffs and simdutf. The static archive contained GNU gettext libintl members. No gettext, libintl, bindtextdomain or plural expression symbols were observed in the executable’s symbol table.

The package copies this report when the `upstream-with-official-release-shader` arm64 candidate uses the exact archive digest above. `ghostty.notice_scope=matched-arm64-candidate-archive` in `BuildInfo.txt` records that match. The observations describe the inspected executable. Recheck the executable and distribution obligations for each public build.
