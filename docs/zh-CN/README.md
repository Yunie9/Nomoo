<p align="center">
  <img src="../../brand/AppIcon.appiconset/icon_128x128@2x.png" width="96" alt="">
</p>

<h1 align="center">Nomoo</h1>

<p align="center">
  <strong>为编程 Agent 打造的 macOS 原生终端</strong><br>
  基于 Ghostty。多个 Agent 并行工作时，你可以专心看改动，随时一键回到需要你的终端。
</p>

<p align="center">
  <a href="#安装">安装</a> ·
  <a href="#构建与启动">构建</a> ·
  <a href="#试试夜航手记">示例</a> ·
  <a href="CLI.md">CLI</a> ·
  <a href="INDEX.md">文档</a> ·
  <a href="../../README.md">English</a>
</p>

![Nomoo 的 Nightfall 工作区。左上角的 amtop 显示 CPU 和内存曲线，下方是终端，右侧是 Markdown 报告，侧栏显示 Codex 正在运行，测试已完成，OpenCode 正在等待。](../images/nomoo.png)

<p align="center">
  <em>Codex 正在运行，OpenCode 等待回复。左上角的 <a href="https://github.com/Yunie9/amtop">amtop</a> 用示例数据展示 CPU 和内存占用。</em>
</p>

## 一个项目，多个工作台

照常启动你惯用的 Agent，配置和审批流程都不变。在上图的 **Nightfall** 工作区里，每项任务都有自己的**工作台（Desk）**。一个工作台就是一屏终端和文件。

**切换任务。** 按 <kbd>⌘[</kbd> 或 <kbd>⌘]</kbd> 切换工作台。各工作台保留自己的标签页、分屏和焦点，后台的命令继续运行。

**调整布局。** 把标签拖到另一个工作台，或将整个工作台拖到另一个工作区。按 <kbd>⇧⌘E</kbd> 打开文件面板，选择「在标签页中打开」，再拖到终端旁边分屏。

**查看改动。** 按住 ⌘ 点击终端输出中的 `report.py:16`，直接定位到第 16 行。可以就地改代码、预览 Markdown 和 HTML，也可以按住 ⇧⌘ 点击路径，交给惯用的应用打开。

**回到需要你的终端。** 脚本和 Agent 已有的 Hook 可以通过 CLI [更新状态或发送通知](NOTIFICATIONS.md)，不抢输入焦点。按 <kbd>⇧⌘U</kbd> 跳到最新未读通知所在的标签页。

Nomoo 使用 Swift、AppKit 和 GhosttyKit 构建。永久免费、开源、离线可用，无需注册，没有订阅和遥测。

## 安装

**Apple Silicon · macOS 14 及以上**

使用 Homebrew 安装 Nomoo 和配套的 `nomoo` 命令行工具。

```sh
brew install --cask yunie9/tap/nomoo
open -a Nomoo
```

也可以直接[下载 ZIP 安装包](https://github.com/Yunie9/Nomoo/releases/latest)。应用采用 Ad-hoc 签名，未经 Apple 公证。如果 macOS 拦截启动，请查看[首次打开说明](Packaging.md#安装-nomoo)。

## 构建与启动

按[开发指南](DEVELOPMENT.md#构建应用)选用完整版 Xcode（含 Swift 6 和 Metal Toolchain），并准备 Zig 0.17.0 和 Python 3.9 或更高版本。首次构建需要联网下载依赖。

```sh
git clone https://github.com/Yunie9/Nomoo.git
cd Nomoo
sh scripts/package.sh --check-dev
sh scripts/package.sh --standard
open .build/releases/Nomoo-latest-dev/Nomoo.app
```

**Nomoo Dev** 使用本机临时签名，内含 `nomoo` 命令行工具，与正式版的[配置和工作区相互独立](CONFIGURATION.md#数据目录)。

## 试试夜航手记

用[示例数据](demo/README.md)体验上图的三分屏布局。示例在左上角打开 Python 源码，无需安装 amtop、Agent 或准备 API 密钥。在 Nomoo Dev 中按 <kbd>⌃⌘O</kbd>，选中刚克隆的仓库目录，在新终端里运行下面的命令。

```sh
desk=$(nomoo layout apply demo/nightfall.json --field id) && nomoo focus "$desk"
```

[模板](../../demo/nightfall.json)会新建一个工作台。左下角的终端已进入 `demo/` 目录，直接运行 `python3 report.py`。点击右侧的「夜航手记」标签页，对照记录检查总曝光时间是否为 **78 分钟**。

按住 ⌘ 依次点击输出里的 `report.py:8` 和 `report.py:16`，左上角的编辑器会在同一标签页内跳到对应行。

### 给自己发一条复核提醒

点回左下角的终端，运行下面两行命令。在脚本或 Agent 的 Hook 里，即使你切换了工作台，`self` 仍指向发出命令的标签页。

```sh
nomoo --api 2 tab set self --status waiting
nomoo --api 2 notify --kind waiting --title "请复核夜航手记" --silent
```

按 <kbd>⌘[</kbd> 切到上一个工作台，再按 <kbd>⇧⌘U</kbd> 跳回来。读过通知，蓝点就会消失。表示等待的沙漏仍会保留，直到你更新状态或用 `nomoo tab set self --status ""` 清除它。

[快速上手](GETTING-STARTED.md) · [保存自己的布局](CLI-LAYOUT.md#复用一个-desk) · [终端自动化](CLI-TERMINAL.md)

## 本机数据与隐私

正常退出后再次打开 Nomoo，会[恢复布局和已保存的输出](USAGE.md#关闭归档与恢复)，并启动新的 Shell。Agent 和其他程序需要手动重启。

默认情况下，同一 macOS 用户下的程序可以通过 CLI 读取和控制终端。归档工作区或退出时，Nomoo 会在本机明文保存每个终端最近最多 1 MiB 的输出。可在[设置 → 通用 → 隐私](USAGE.md#本机隐私)中分别关闭这两项功能或清除已保存的输出。Shell 命令历史单独管理。

---

<p align="center"><strong>Everything you need. Nothing more.</strong></p>

<p align="center">
  <a href="BRAND.md">为什么是牛角？</a> ·
  <a href="CONTRIBUTING.md">贡献指南</a> ·
  <a href="https://github.com/Yunie9/Nomoo/issues/new/choose">反馈问题</a> ·
  <a href="SECURITY.md">安全问题</a> ·
  <a href="CHANGELOG.md">更新记录</a>
</p>

<p align="center">
  <a href="../../LICENSE">MIT 许可证</a> © Nomoo contributors · <a href="LICENSE.md">中文参考译文</a> · <a href="../../third-party/NOTICES.md">第三方声明</a>
</p>
