[English](en.md)

**Nomoo 0.1.0 · Apple Silicon · macOS 14 及以上**

在基于 Ghostty 的终端里并排运行编程 Agent、测试和 Shell。给每项任务分配一个工作台，切换时保留各自的分屏和焦点。

- ⌘ 点击终端输出中的文件路径，在旁边查看代码。⇧⌘ 点击则交给常用应用打开。
- 用内置的 `nomoo` CLI 更新进度、发送通知。按 ⇧⌘U 跳到最近有未读通知的标签页。
- 暂时不用的工作区可以关闭。需要时，从工作区历史重新打开，回到原来的工作台、分屏和文件。

### 开始使用

**本版采用 Ad-hoc 签名，未经 Apple 公证。** macOS 可能要求手动确认首次启动。如果[发布页](https://github.com/Yunie9/Nomoo/releases/tag/v0.1.0)的 **Assets** 中有 `Nomoo-0.1.0-…-arm64.zip`，可直接[校验并安装应用](../../zh-CN/Packaging.md#安装-nomoo)。**Source code** 压缩包需要在本机构建。

[从源码构建 Nomoo Dev](../../zh-CN/README.md#构建与启动)，然后[试试夜航手记](../../zh-CN/README.md#试试夜航手记)。Nomoo Dev 与 Nomoo 分别保存设置和工作区。

重启后，Nomoo 会在新 Shell 中恢复布局和已保存的终端输出。原先运行的程序需要重新启动。默认情况下，同一用户下的本地程序可通过 CLI 操作终端，输出以明文保存在本机。请[查看隐私设置](../../zh-CN/README.md#本机数据与隐私)。
