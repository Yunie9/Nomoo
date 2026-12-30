# Nomoo 开发指南

[English](../DEVELOPMENT.md) · 简体中文 · [文档导航](INDEX.md)

[快速上手](GETTING-STARTED.md) · [打包指南](Packaging.md) · [测试](TESTING.md) · [发布流程](RELEASING.md)

请在仓库根目录运行命令。应用最低支持 macOS 14，开发构建和持续集成（CI）面向 Apple Silicon。构建应用需要使用较新的 Xcode 工具链，开发机的系统要求可能高于应用的最低运行要求。

## 本地检查

准备好 Swift 6、Python 3.9 或更高版本、zsh 和 macOS 命令行工具后，运行以下命令。

```sh
sh scripts/ci.sh --static
sh scripts/ci.sh
```

第一条命令检查元数据、脚本、文档链接和随包分发的声明。第二条还会按照锁定版本执行 SwiftPM 构建、运行离线 CLI 检查，以及少量存储、配置和终端测试。首次运行时 SwiftPM 可能下载依赖。两条命令都不会启动交互式终端窗口，也无需签名身份。

修改编辑器时，请安装 Node.js 和 npm，运行 `sh scripts/check-editors.sh`。CI 会单独执行这一步，按照各自的锁文件在临时目录重建两个编辑器，逐字节比对 HTML 和声明文件。若资源有变化，请按 [Monaco](MONACO.md) 和 [Markdown](MARKDOWN.md) 的说明重新生成。常规应用构建直接使用仓库内的资源。

## 构建应用

1. 安装完整版 Xcode，在 **Xcode → Settings → Components** 中安装 Metal Toolchain。详见 [Apple 组件指南](https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components)。
2. 安装 [Zig 0.17.0](https://ziglang.org/download/)。将其加入 `PATH`，或将 `NOMOO_ZIG` 设为可执行文件路径。[引擎版本脚本](../../scripts/ghostty-version.sh)包含 Apple Silicon 压缩包的校验摘要。
3. 为当前 Shell 选择开发工具目录，检查工具并构建应用。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
sh scripts/package.sh --check-dev
sh scripts/package.sh --standard
open .build/releases/Nomoo-latest-dev/Nomoo.app
```

开发预检会检查源码文件、Xcode、Metal 和指定版本的 Zig，无需下载依赖或提供签名凭据。单独运行 `sh scripts/resolve-zig.sh` 可以查看实际使用的 Zig 路径。构建脚本会在 `.build/upstream/` 检出指定版本的 Ghostty，编译原生框架和着色器，构建 Xcode 应用并将 CLI 安装到应用包内。随后脚本会解压 ZIP，验证签名和资源。检查全部通过后，固定开发入口才会指向新版本。需要使用单独获取的框架进行实验构建时，请参阅[打包指南](Packaging.md)。

使用 Xcode 开发时，先运行 `sh scripts/build-upstream-ghosttykit.sh`，再打开 `Nomoo.xcodeproj`，选择共享的 Nomoo scheme。共享方案按当前构建配置编译并嵌入锁定依赖的 SwiftPM CLI，Debug 调试时也可以直接使用。两种配置都会启动 Nomoo Dev。若要测试打包版，请启动它并在外部 Shell 中执行以下命令。

```sh
cli=.build/releases/Nomoo-latest-dev/Nomoo.app/Contents/Helpers/nomoo
"$cli" --version
"$cli" workspace list --json
```

开发 **Nomoo Dev** 时可以保持 **Nomoo** 正式版运行。Xcode 以及 `--standard`、`--preview`、`--upstream-candidate` 构建的应用共用[开发版目录](CONFIGURATION.md#数据目录)。切换不同的开发包前，请先退出上一个开发包。如果之前的开发包和正式版共用数据，请参阅[升级说明](CONFIGURATION.md#升级)。

自动化检查请使用[隔离测试入口](TESTING.md)。例如，`swift Tests/StartupFocus.swift --open-folder` 会用临时工作区和套接字启动新实例。请在已解锁的 Mac 上运行。

## 在哪里修改代码

| 领域 | 主要入口 | 必须保持的行为 |
| --- | --- | --- |
| 窗口与布局 | [应用](../../Sources/NomooApplication.swift)、[窗口](../../Sources/WorkspaceWindow.swift)、[状态](../../Sources/WorkspaceState.swift) | 工作区包含工作台。每个工作台以分屏排列标签页。移动标签页时保留其身份。 |
| 终端 | [引擎](../../Sources/TerminalEngine.swift)、[视图](../../Sources/TerminalView.swift)、[关闭流程](../../Sources/TerminalShutdown.swift) | 焦点、可见性和进程生命周期相互独立。终端隐藏后继续运行。 |
| 文件 | [加载](../../Sources/FileLoading.swift)、[文档](../../Sources/DocumentPane.swift)、[Monaco](../../Sources/MonacoHost.swift) | 切换分屏、保存或关闭时保护尚未保存的编辑内容。 |
| 命令 | [CLI](../../CLI/Commands)、[共享类型](../../CLI/Shared)、[核心](../../Sources/NomooCore.swift) | 脚本通过 CLI 调用，IPC 传输是内部实现。界面与自动化共用选择和生命周期规则。 |
| 持久化 | [检查点](../../Sources/WorkspaceCheckpoints.swift)、[持久化](../../Sources/WorkspacePersistence.swift)、[存储](../../Sources/WorkspaceStore.swift) | 恢复工作区时还原上下文，绝不重放此前运行的命令。 |
| 设置 | [配置](../../Sources/ApplicationConfiguration.swift)、[结构定义](../schemas)、[快捷键](../../Sources/FileEditorPreferences.swift) | 修改生效前先校验。菜单、快捷键提示和 CLI 输出保持一致。 |

### 终端会话与恢复

终端标签页持有 Ghostty Surface。AppKit 将输入、焦点、可见性和像素尺寸传给 GhosttyKit。工作台隐藏时可以停止绘制，PTY 仍继续运行。移动标签页保留原会话。应用启动时加载包内的[终端默认配置](../../Sources/m0.ghostty)，与用户的 Ghostty 配置相互独立。

工作区文件逐个原子替换。修改[检查点](../../Sources/WorkspaceCheckpoints.swift)和[恢复流程](../../Sources/WorkspacePersistence.swift)时，请保持以下顺序。

1. 归档时，若开启输出保存，先采集终端输出。随后保存当前活动布局，写入归档，最后从活动布局中移除工作区。
2. 重新打开时，先写入新的活动布局，再清理归档。中断后若两边有相同 ID 的工作区，以活动布局为准。只有已保存的布局都不再引用某份历史时，才能清理它。
3. 单独关闭窗口时，先保存布局和归档，再停止该窗口的会话。若开启输出保存，更新归档输出。保存其余窗口的布局后再释放视图。关闭窗口会丢弃其中未归档的工作区。
4. [退出应用](../../Sources/ApplicationTermination.swift)时，停止任务前先保存布局。若开启输出保存，停止前后各采集一次，尽量保留 TUI 退出时的恢复提示。每次写完一个终端再采集下一个，限制内存占用。最后一轮只重试失败的写入，避免重复中断任务。
5. 重启时，[TerminalView](../../Sources/TerminalView.swift) 在收到回放结束标记前保留旧快照。回放中途或失败时，不能用不完整的输出覆盖上一次的完整历史。

### 品牌资源

产品名写作 **Nomoo**，字标和 CLI 使用小写 **nomoo**，环境变量以 `NOMOO_` 开头。保留 [Obsidian Glass 母图](../../brand/Nomoo-Obsidian-Glass.png)的五个银灰色三角切面、均匀的墨黑磨砂底板和留白。

在仓库根目录运行 `sh brand/export.sh` 可重新生成应用图标。检查[导出的 PNG](../../brand/Nomoo-Icon.png) 和[图标集](../../brand/AppIcon.appiconset)中的十张图片，尤其注意透明边缘和小尺寸轮廓。[构建脚本](../../scripts/build-icon.sh)将图标集封装为 ICNS。[透明标志](../../brand/Nomoo-Mark.svg)与[简化矢量图标](../../brand/Nomoo-Icon.svg)是分别维护的品牌资源。

## 更新文档

从[文档导航](INDEX.md)开始。项目以英文文档为主，英文页面保留在原目录，简体中文译文集中放在 `docs/zh-CN/`。例如，`docs/CLI.md` 对应 `docs/zh-CN/CLI.md`。中文目录中的 `README.md` 是项目首页，`INDEX.md` 是文档导航。成对更新两版内容，尤其注意支持的系统、构建命令和首个示例。每页链接到另一语言版本，其他站内链接优先指向同语言页面。具体设置和命令语法写入对应的参考页，从指南链接过去。

个人笔记和本机测量记录请放在 `docs/local/`。提交补丁前运行 `sh scripts/ci.sh --static` 检查链接。在 Git 工作区内，检查器会包含新建文件，即使被忽略的文件存在于本机，指向它们的链接也无法通过检查。

## 持续集成

[CI](../../.github/workflows/ci.yml) 会在拉取请求、推送至 `main` 及手动运行时执行同样的检查。[发布工作流](../releases/README.zh-CN.md)在新版本标签上复用 CI，然后构建 macOS 应用并验证包内 CLI。GhosttyKit 缓存键包含运行器架构、Xcode、SDK 和锁定版本的构建脚本。未命中缓存时，需要联网获取上游源码、Zig 和 Apple 工具链组件。非拉取请求触发的构建会保留开发归档七天。归档使用本机临时签名。

请根据[测试指南](TESTING.md)选择与改动相关的界面检查。说明未覆盖的项目，特别是真实输入法、VoiceOver、前台激活和多显示器行为。审查要求见[贡献指南](CONTRIBUTING.md)。
