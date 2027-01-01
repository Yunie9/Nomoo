# Nomoo 文档导航

[English](../README.md) · 简体中文 · [项目首页](README.md)

[Nomoo 为什么有一对牛角？](BRAND.md) · 聊聊名字、图标，以及我们如何决定一个功能做到哪一步就够了。

## 第一次使用

1. [安装 Nomoo](README.md#安装)，或[构建 Nomoo Dev](DEVELOPMENT.md)。
2. 使用[示例文件](demo/README.md)，按照[快速上手指南](GETTING-STARTED.md)打开项目、拆分工作台并发送通知。
3. 阅读[使用手册](USAGE.md)，了解日常操作、[关闭与恢复](USAGE.md#关闭归档与恢复)和[本机隐私设置](USAGE.md#本机隐私)。

## 操作与参考

| 想做什么 | 参考 |
| --- | --- |
| 选择工作区目录，了解新终端和文件搜索从哪里开始 | [工作区目录与自动标题](WORKSPACE-ROOT.md) |
| 打开输出中的路径、定位报错行或交给外部应用 | [文件与链接](USAGE.md#打开文件和链接) · [文件面板](KEYBINDINGS.md#文件面板) |
| 调整外观、终端行为和按键 | [配置文件](CONFIGURATION.md) · [快捷键](KEYBINDINGS.md) |
| 编写脚本，定位工作区、工作台或标签页 | [CLI 命令参考](CLI.md) · [ID 与调用上下文](CLI-CORE.md) |
| 在命令行打开目录或文件 | [直接打开路径](CLI.md#直接打开路径) |
| 在终端旁浏览文件 | [文件与活动工具标签](USAGE.md#在标签页中打开文件面板或活动面板) · [搜索与文件操作](USAGE.md#搜索和文件详情) |
| 使用鼠标调整工作台布局 | [拖动标签和分屏](USAGE.md#移动窗口和标签) |
| 通过 CLI 移动标签页、创建分屏或复用布局 | [布局命令与模板](CLI-LAYOUT.md) |
| 启动命令、读取输出或向 TUI 输入文本 | [终端命令](CLI-TERMINAL.md) |
| 设置状态、发送通知并跳回任务 | [通知与状态](NOTIFICATIONS.md) |

运行 `nomoo help` 查看命令列表，或用 `nomoo help terminal` 查看终端操作。

## 参与开发与发布

- [贡献指南](CONTRIBUTING.md) · [Agent 工程约定](AGENT-GUIDE.md) · [开发指南与源码入口](DEVELOPMENT.md) · [界面设计规范](DESIGN.md) · [测试指南](TESTING.md)
- [Monaco 编辑器](MONACO.md) · [Markdown 编辑器](MARKDOWN.md) · [第三方声明](../../third-party/NOTICES.md)
- [打包指南](Packaging.md) · [发布流程](RELEASING.md) · [更新记录](CHANGELOG.md) · [安全政策](SECURITY.md)
