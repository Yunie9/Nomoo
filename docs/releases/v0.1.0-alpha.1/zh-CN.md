# Nomoo v0.1.0-alpha.1 · 首个源码预览版

[English](en.md) · Apple Silicon · macOS 14 及以上

Nomoo 是基于 Ghostty、为编程 Agent 打造的 macOS 原生终端。你可以在一个分屏里运行惯用的 Agent，在另一个分屏里跑测试。测试失败时，直接在报错旁打开对应的代码行。

## 值得一试

- **一项任务，一个工作台。** 同一工作区里的每个工作台（Desk）都有独立的分屏布局。切回来时，焦点仍在上次使用的标签页。
- **从输出跳到代码。** 按住 ⌘ 点击终端里的文件路径，就能在旁边打开文件。按住 ⇧⌘ 点击，则交给惯用的外部应用。
- **需要你时再切回来。** 在脚本里用内置的 `nomoo` CLI 发通知，按 ⇧⌘U 跳转到最新一条未读通知对应的标签页。

## 构建与启动

首版仅提供源码。请先[检查构建环境](https://github.com/Yunie9/Nomoo/blob/v0.1.0-alpha.1/docs/zh-CN/README.md#构建与启动)，再运行以下命令构建这个版本的 Nomoo Dev。

```sh
git clone --branch v0.1.0-alpha.1 --depth 1 https://github.com/Yunie9/Nomoo.git
cd Nomoo
sh scripts/package.sh --check-dev
sh scripts/package.sh --standard
open .build/releases/Nomoo-latest-dev/Nomoo.app
```

无需安装 Agent，跟着[夜航手记示例](https://github.com/Yunie9/Nomoo/blob/v0.1.0-alpha.1/docs/zh-CN/README.md#试试夜航手记)就能体验分屏工作流。

## 使用前请留意

- 重新打开 Nomoo 时会恢复布局和已保存的终端输出。退出前仍在运行的程序需要手动重启。
- 默认情况下，同一 macOS 账户下的程序可通过 CLI 控制终端，最近的输出会以明文保存在本机。可在[隐私设置](https://github.com/Yunie9/Nomoo/blob/v0.1.0-alpha.1/docs/zh-CN/README.md#本机数据与隐私)中调整。
