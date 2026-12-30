# Ghostty 1.4.0 third-party notices

This inventory collects notices for dependencies of [Ghostty 1.4.0 commit 83fb95624b0439ee660c2679b43b38c8b63769cd](https://github.com/ghostty-org/ghostty/tree/83fb95624b0439ee660c2679b43b38c8b63769cd). It covers source dependencies from the pinned manifests and components observed in an arm64 candidate. For a packaged build, `BuildInfo.txt` records the selected archive digest and notice scope. Packages using the matching arm64 candidate archive also carry `Audited-Arm64-Candidate.md` with observations from the inspected executable. Other builds carry this source inventory and its notice texts. Verify the actual linked contents when preparing a distribution build.

The app bundle places Ghostty's [MIT license](../Ghostty-LICENSE) alongside these notices. Swift Argument Parser has its own adjacent notice. For the engine inventory, the source manifests are Ghostty's [`build.zig.zon`](https://github.com/ghostty-org/ghostty/blob/83fb95624b0439ee660c2679b43b38c8b63769cd/build.zig.zon) and the [`pkg/` manifests](https://github.com/ghostty-org/ghostty/tree/83fb95624b0439ee660c2679b43b38c8b63769cd/pkg). The files here retain upstream notices from those pinned sources and the cited font and compiler releases.

## Font notices

The font set below was identified in the pinned source and checked in an arm64 candidate.

| Font | Upstream and notices |
| --- | --- |
| `JetBrainsMono-Regular.ttf`, `JetBrainsMono[wght].ttf`, `JetBrainsMono-Italic[wght].ttf`, `JetBrainsMonoNoNF-Regular.ttf` | [JetBrains Mono 2.304](https://github.com/JetBrains/JetBrainsMono/tree/v2.304) and Ghostty's vendored `JetBrainsMonoNoNF-Regular.ttf`. [SIL OFL 1.1](JetBrains-Mono-OFL.txt) and [authors](JetBrains-Mono-AUTHORS.txt). |
| `SymbolsNerdFont-Regular.ttf` | [Nerd Fonts 3.4.0](https://github.com/ryanoasis/nerd-fonts/tree/v3.4.0). [Symbols-only archive notice](NerdFonts-SymbolsOnly-LICENSE.txt) and [release license overview](nerd-fonts-release-LICENSE.txt). |

Symbols Nerd Font incorporates glyphs from several icon projects. The [tagged Nerd Fonts license audit](https://github.com/ryanoasis/nerd-fonts/blob/v3.4.0/license-audit.md) labels Font Logos “Unlicensed”. The [input font](https://github.com/ryanoasis/nerd-fonts/blob/v3.4.0/src/glyphs/font-logos.ttf) identifies itself as Font Logos 1.3.0, copyright 2014–2024 Lukas W. The corresponding [Font Logos v1.3.0 license](https://github.com/Lukas-W/font-logos/blob/e92426e28ee5bbf4ca328b33e3a393b7a5045f01/LICENSE) is the Unlicense. Its text is included in [FontLogos-LICENSE.txt](FontLogos-LICENSE.txt). The [project's README](https://github.com/Lukas-W/font-logos/blob/v1.3.0/README.md) separately calls out brand trademarks.

These are source-level findings. The [maintainer's discussion](https://github.com/ryanoasis/nerd-fonts/discussions/1908) describes limitations of the archive notice. Verify the glyphs, attribution and trademark considerations for the actual distribution build.

## Engine, compiler and source dependencies

The inventory includes source dependencies and compiler notices. Optimized or vendored components may appear under aggregate Ghostty objects in an app's symbol table.

| Component | Version or source pin | Notice |
| --- | --- | --- |
| FreeType | 2.13.2 | [License choices](FreeType-LICENSE.txt), [FreeType License](FreeType-FTL.txt) |
| libpng | 1.6.43 | [License](libpng-LICENSE.txt) |
| zlib | 1.3.1 | [License](zlib-LICENSE.txt) |
| Oniguruma | 6.9.9 | [Copying](Oniguruma-COPYING.txt) |
| glslang | Ghostty wrapper 14.2.0, Zig hash `N-V-__8AABzkUgISeKGgXAzgtutgJsZc0-kkeqBBscJgMkvy` | [License](glslang-LICENSE.txt) |
| SPIRV-Cross | Ghostty wrapper 13.1.1, Zig hash `N-V-__8AANb6pwD7O1WG6L5nvD_rNMvnSc9Cpg1ijSlTYywv` | [License](SPIRV-Cross-LICENSE.txt) |
| Dear ImGui and generated C bindings | 1.92.5 docking and Dear Bindings v0.17, generated archive Zig hash `N-V-__8AANT61wB--nJ95Gj_ctmzAtcjloZ__hRqNw5lC1Kr` | [Dear ImGui license](Dear-ImGui-LICENSE.txt). The pinned generated archive carries no separate notice. |
| Wuffs | `7411f488fe2e2c205c3d3b3d28638b7356522930`, amalgamation `0.4.0-alpha.10+3966.20260623` | [License overview](Wuffs-LICENSE.txt), [Apache-2.0](Wuffs-LICENSE-APACHE.txt), [MIT](Wuffs-LICENSE-MIT.txt) |
| pixels | `pkg/wuffs/build.zig.zon`, Zig hash `N-V-__8AADYiAAB_80AWnH1AxXC0tql9thT-R-DYO1gBqTLc` | [License](pixels-LICENSE.txt) |
| Highway | `66486a10623fa0d72fe91260f96c892e41aceb06` | [License](Highway-LICENSE.txt), [BSD-3-Clause notices](Highway-LICENSE-BSD3.txt) |
| simdutf | 9.0.0 in the vendored `pkg/simdutf/vendor/simdutf.h` | [MIT](simdutf-LICENSE-MIT.txt), [Apache-2.0](simdutf-LICENSE-APACHE.txt), [embedded PyTorch notice](simdutf-isadetection-BSD-notice.txt) |
| stb_image, stb_image_resize | Pinned Ghostty `src/stb/` sources | [stb_image licenses](stb_image-licenses.txt), [stb_image_resize licenses](stb_image_resize-licenses.txt) |
| Zig compiler runtime | 0.17.0 | [License](Zig-0.17.0-LICENSE.txt) |
| libxev | `819ffa180ca20e31c7eded74e2e1aceb1eab557f` | [License](libxev-LICENSE.txt) |
| Zig ObjC | `3352c12a868f8787ab71bf2ca6eab9fcfb635c52` | [License](Zig-ObjC-LICENSE.txt) |
| vaxis | `6fd944a27fb3d6f596e981076381a3131f2448b4` | [License](vaxis-LICENSE.txt) |
| z2d | 0.13.0, `40af3e84a4e15a9f31d126b3f281f23ce6a3dae5` | [MPL-2.0](z2d-LICENSE.txt), [additional notices](z2d-COPYING.txt) |
| zf | 0.11.0, `87153bb86b75d21fbac897b738f316d449f5d0c9` | [License](zf-LICENSE.txt) |
| uucode | 0.2.0, `ea62149739404a73c202b48a33bf6dd2af4bd9b0` | [MIT](uucode-LICENSE.md), [Unicode notice](uucode-LICENSE-unicode.txt), [Hoehrmann notice](uucode-LICENSE-Hoehrmann.txt) |
| GNU gettext libintl | 0.24 | [LGPL-2.1](gettext-libintl-COPYING.LIB.txt). Check the linked artifact for each distribution build. |

Recheck this inventory when changing the engine, compiler, build flags or linked architecture. Public redistribution requires resolution of the remaining font and generated-source questions and review of applicable source and notice obligations.
