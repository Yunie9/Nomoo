# Nomoo 构建、分发与维护

[English](../Packaging.md) · 简体中文 · [文档导航](INDEX.md)

[开发指南](DEVELOPMENT.md) · [GitHub 签名与发行流程](RELEASING.md) · [日常测试](TESTING.md)

## 安装 Nomoo

在运行 macOS 14 或更高版本的 Apple Silicon Mac 上，前往[发布页](https://github.com/Yunie9/Nomoo/releases)，展开目标版本的 **Assets**。如果只有 **Source code** 压缩包，请按下文[从源码构建](#标准-xcode-构建)。

1. 将应用压缩包 `Nomoo-…-arm64.zip` 和同名的 `.zip.sha256` 校验文件下载到同一个空文件夹，保留原文件名。
2. 在终端中进入该文件夹，运行 `shasum -a 256 -c Nomoo-*-arm64.zip.sha256`。确认对应 ZIP 文件显示 `OK` 后再继续。
3. 解压后将 **Nomoo.app** 拖入「应用程序」，从那里打开。如果要替换旧版，请先[备份数据](#升级回退与卸载)。

**首次打开**　Ad-hoc 包未经 Apple 公证，签名无法证明发布者身份。校验值用于核对下载文件与发布附件是否一致。如果 macOS 拦截启动，请阅读 [Apple 说明](https://support.apple.com/zh-cn/102445)。仅在确认来源可信且文件校验通过后，才考虑使用「系统设置 → 隐私与安全性 → 仍要打开」（如有）。保持 Gatekeeper 开启。

## 标准 Xcode 构建

目标系统为 macOS 14 或更新版本。标准构建需要配有 Swift 6 的完整 Xcode、Metal Toolchain、Python 3.9 或更高版本及 Zig 0.17.0。可为本次命令指定 `DEVELOPER_DIR` 和 `NOMOO_ZIG`，无需改动系统默认开发工具。首次构建需下载固定版本的 Ghostty、Zig 依赖和 SwiftPM 依赖。仓库已包含预生成的编辑器资源，打包不需要 Node.js。

```sh
sh scripts/package.sh --standard
open .build/releases/Nomoo-latest-dev/Nomoo.app
```

若系统选用 Command Line Tools，下面的子 Shell 只检查当前 Mac 的 Xcode 和着色器工具。构建时可为同一条打包命令指定 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`。缺少 Metal Toolchain 时，已有 GhosttyKit 的开发者可以先用[候选构建](#对照与候选构建)验证应用。

```sh
(
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  sh scripts/package.sh --check-dev
)
```

标准构建从固定的 Ghostty 1.4.0 提交编译着色器与 GhosttyKit。Zig 依赖缓存在 `.build/upstream/zig-cache-<zig-version>/`，与本地着色器实验分开存放。即使构建过候选包，首次标准构建也可能需要下载依赖。

在 Xcode 中调试时，先运行 `sh scripts/build-upstream-ghosttykit.sh`，再打开 [Nomoo.xcodeproj](../../Nomoo.xcodeproj) 并运行共享的 Nomoo 方案。Debug 和 Release 都会通过 SwiftPM 编译并嵌入 CLI。

开发 CI 仅在 Xcode、SDK、构建脚本指纹和框架文件摘要均匹配时复用缓存。校验失败时重新编译。正式版始终从源码构建 GhosttyKit。

## 身份与版本

[Info.plist](../../Sources/Info.plist) 是应用版本、构建号与引擎版本的来源。每个对外分发的构建递增 `CFBundleVersion`，发布新版本时调整三段式 `CFBundleShortVersionString`。打包脚本核对归档里的应用和 CLI 版本。独立 SwiftPM 工具没有关联的应用，`--version` 输出 `development`。

| 应用 | Bundle ID | 构建方式 | `.build/releases/` 下的产物 |
|---|---|---|---|
| Nomoo Dev | `dev.nomoo.preview` | `--standard`、`--preview`、`--upstream-candidate` | `Nomoo-latest-dev/Nomoo.app` |
| Nomoo | `dev.nomoo.app` | `--release` | 发行目录内的 `Nomoo-版本-构建号-架构.zip` |

Nomoo Dev 和 Nomoo 可以同时运行，各自使用[独立的配置和会话目录](CONFIGURATION.md#数据目录)。每个包都在 `Contents/Helpers/nomoo` 提供 CLI。在外部 Shell 中请使用目标应用内 CLI 的完整路径。打包正式版会保留 Nomoo Dev 的启动链接。

帮助菜单默认指向 [Yunie9/Nomoo](https://github.com/Yunie9/Nomoo) 的项目主页、发行记录和问题反馈。分支项目可以在打包时通过 `NOMOO_PROJECT_URL` 指定自己的 HTTPS GitHub 仓库根地址。本机开发包显式传空字符串时显示离线说明。诊断复制仅含版本、构建号、渠道、系统版本和 CPU 架构，发送前请自行检查。应用不会自动上报。

## 发行打包

用完整 Xcode 和 Metal 工具链，在干净的发布提交上依次运行 `sh scripts/package.sh --check-release` 和 `sh scripts/package.sh --release`。默认的 `NOMOO_RELEASE_SIGNING=adhoc` 在本机依次签名 CLI 和应用，解压后复验两者，并在 `BuildInfo.txt` 中记录签名方式。无需 Apple 凭据，不影响 Nomoo Dev。

如需 Apple 公证，在两条命令前导出 `NOMOO_RELEASE_SIGNING=developer-id`，并设置完整的 Developer ID Application 身份名 `NOMOO_SIGN_IDENTITY` 与 notarytool 配置名 `NOMOO_NOTARY_PROFILE`。可通过 `NOMOO_SIGN_KEYCHAIN` 和 `NOMOO_NOTARY_KEYCHAIN` 指定钥匙串。仅此模式向 Apple 提交应用、装订票据并检查 Gatekeeper。公证失败时终止打包。

人工审阅最终包所用字体、引擎和声明。从真实下载地址获取 ZIP，保留隔离属性，在干净用户账户拖入「应用程序」。验证首次打开、通知授权、Finder 打开、命令行、升级、退出恢复与回退。仅在通过后发布相应架构的下载版。

## 升级、回退与卸载

- 如果之前的开发包使用正式版目录，请先查看[升级说明](CONFIGURATION.md#升级)。新开发包不会改动这些目录。
- 先退出要升级的应用，备份该应用的[配置与会话数据](CONFIGURATION.md#数据目录)。备份可能包含私人输出，请妥善保管。手动替换应用，启动后确认工作区恢复并运行包内 `nomoo workspace list --json`。外部 Shell 如有自建 CLI 链接，核对目标为当前应用的 `Contents/Helpers/nomoo`。
- 回退时先完整退出，另存新版本数据，恢复旧应用与同一时间点的两份目录。不要直接让旧版覆写新版状态。工作区恢复不会重启之前执行的程序。
- 仅移除应用会保留配置与会话。若只想移除终端输出，使用「设置 → 通用 → 隐私 → 清除已保存的输出」，这会保留 Shell 历史。彻底移除时退出应用后仅检查并移除该应用的两个目录和为它创建的启动链接。勿删除系统 Shell 历史或其他终端配置。

## 对照与候选构建

日常使用推荐[标准 Xcode 构建](#标准-xcode-构建)。以下两种模式供开发者校验独立的引擎产物，不能直接用于发行。`--preview` 会下载固定版本的 GhosttyKit 对照包并校验 SHA-256。

```sh
sh scripts/package.sh --preview
```

已有上游源码构建产物时，指定 GhosttyKit 路径及该次构建声明的源码提交，生成独立的上游候选包。构建记录包含实际链接的静态库摘要。

```sh
NOMOO_GHOSTTYKIT=/absolute/path/to/GhosttyKit.xcframework \
NOMOO_GHOSTTY_SOURCE_COMMIT=83fb95624b0439ee660c2679b43b38c8b63769cd \
sh scripts/package.sh --upstream-candidate
```

[arm64 候选构建实验](../../scripts/build-upstream-experiment.py)使用经校验的 Ghostty 1.4.0 应用中的 Metal 库。[审查记录](../../third-party/Ghostty-1.4.0-arm64-candidate-audit.md)只适用于摘要匹配的归档。候选构建成功后，仍需独立验证标准构建的 Metal 编译流程。

## 产物与校验

本机打包在 `.build/releases/` 下生成独立目录，包含 `Nomoo.app`、ZIP、校验文件和 `BuildInfo.txt`。包针对构建机的架构，使用本机 ad hoc 签名。签名前先检查应用身份、Finder 服务、可执行文件架构、构建清单与资源。签名后运行 CLI 的帮助与版本命令，再解压 ZIP，复核签名和包内内容。全部通过后才更新 `Nomoo-latest-dev`。

| 包内位置（相对 `Contents/Resources`） | 来源与检查 |
|---|---|
| `m0.ghostty`、`history.sh`、`Nomoo.icns`、`*.lproj` | 对照源码检查终端默认配置、历史测试脚本和中英文文案，检查图标文件格式 |
| `Nomoo-LICENSE.txt`、`ThirdPartyNotices.md` | 与仓库 [LICENSE](../../LICENSE) 及[第三方索引](../../third-party/NOTICES.md) 逐字节比较 |
| `CLI-Package.resolved`、`Swift-Argument-Parser-LICENSE.txt` | 与 [SwiftPM 锁文件](../../CLI/Package.resolved) 和对应检出版本的许可原文比较 |
| `NomooCode.html`、`MonacoNotices.txt`、`Codicons-LICENSE*.txt` | 核对 [Monaco](MONACO.md) 离线资源与声明。[微软 Codicons](https://github.com/microsoft/vscode-codicons#license) 图标字体另附内容与代码许可，字体来源与哈希见第三方索引 |
| `NomooMarkdown.html`、`MarkdownNotices.txt` | 核对 [Milkdown](MARKDOWN.md) 离线资源与打包模块声明 |
| `Ghostty-LICENSE`、`Ghostty-Third-Party/` | 所有包核对 Ghostty 许可。固定上游版本还核对引擎及字体声明清单。符合归档摘要和构建条件的 arm64 候选包附上[检查记录](../../third-party/Ghostty-1.4.0-arm64-candidate-audit.md) |

公开分发前仍须复核实际链接结果、图标字形署名与商标、分发签名及适用的公证结果。[Nerd Fonts 3.4.0 审查表](https://github.com/ryanoasis/nerd-fonts/blob/v3.4.0/license-audit.md) 将 Font Logos 标为 Unlicensed。检查字体版本后，已补入 [Font Logos 1.3.0 许可原文](../../third-party/ghostty-1.4.0/FontLogos-LICENSE.txt)。出处与核验范围见 [Ghostty 第三方清单](../../third-party/ghostty-1.4.0/README.md)。`ghostty.notice_scope=base-license` 表示该引擎没有匹配的完整清单，仅供本机对照。

进入与构建版本对应的源码目录，运行[归档校验脚本](../../scripts/verify-package.py)。请把 ZIP、`.zip.sha256` 和 `BuildInfo.txt` 放在同一目录。复验不会执行归档中的程序。Developer ID 包还会检查公证票据和 Gatekeeper 评估结果。

```sh
python3 -I scripts/verify-package.py .build/releases/Nomoo-latest-dev/*.zip
```

### 从干净源码复查

发布提交准备好后，在仓库根目录创建独立检出，避免本机未提交文件或旧 `.build` 产物掩盖缺失依赖。下面的命令只读取已提交的 HEAD，不会包含当前工作区的未提交改动。

```sh
scratch=$(mktemp -d)
git clone --local --no-hardlinks . "$scratch/nomoo"
(cd "$scratch/nomoo" && sh scripts/package.sh --standard)
```

若只有已构建的 GhosttyKit，可在独立检出中改用上游候选命令，并传入工具包的绝对路径。该检查覆盖应用、CLI、离线资源与打包流程，标准 Xcode 和引擎源码构建需另行验收。正在检查无 `.git` 的导出源码时，构建记录使用 `nomoo.source.head=unavailable`。

更换引擎版本时，先人工核对清单与上游依赖，随后更新[引擎版本锁定文件](../../scripts/ghostty-version.sh)、应用的 `NomooGhosttyVersion` 与打包脚本中的对应摘要。修订当前固定版本的声明后，在 `third-party/ghostty-1.4.0` 运行 `LC_ALL=C shasum -U -a 256 *.txt *.md > SHA256SUMS`。这里统一换行符，以免检出时的换行转换造成误报。升级编辑器时使用上表链接中的生成脚本同步更新 HTML 与声明，并复核内嵌字体。

### 验证包内 CLI 与通知

启动要验证的应用。在外部 Shell 中进入该 `Nomoo.app` 所在的目录，运行以下命令，确认包内 CLI 列出的是预期的工作区。

```sh
Nomoo.app/Contents/Helpers/nomoo workspace list --json
```

再到 Nomoo 的终端 A 中执行以下命令，并在 5 秒内切到 B。确认 B 的输入不被打断，A 出现未读，默认 **⇧⌘U** 可以跳转。在允许系统通知的环境中另行检查横幅点击。

```sh
sleep 5 && "$NOMOO_CLI_PATH" --api 2 notify --kind done --title "测试完成"
```

在 Nomoo 终端中，CLI 使用调用方的 `NOMOO_TAB_ID` 定位来源。外部调用时通过 `--tab` 指定完整 Tab ID。布局区域的 Pane ID 不可替代 Tab ID。

程序化调用只支持 [CLI](CLI.md)。内部连接参数与地址不属于兼容承诺。测试使用独立实例和私有连接，详见[测试指南](TESTING.md)和[通知与状态](NOTIFICATIONS.md)。
