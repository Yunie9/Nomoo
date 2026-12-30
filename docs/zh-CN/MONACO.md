# Monaco 源码编辑器

[English](../../Build/Monaco/README.md) · 简体中文 · [文档导航](INDEX.md)

文本、代码、Markdown 源码和 HTML 源码使用同一套离线 Monaco。Markdown 预览与富文本编辑由 [Milkdown](MARKDOWN.md) 提供，HTML 预览使用禁用页面脚本的独立 WebView。

## 重建资源

常规应用构建直接复制 `Sources/NomooCode.html` 和 `Sources/MonacoNotices.txt`，无需 Node.js。修改编辑器或升级依赖时，在仓库根目录用 Node.js 和 npm 重新生成这两个文件。

```sh
(
  set -eu
  mkdir -p .build
  dir=$(mktemp -d "$PWD/.build/monaco.XXXXXX")
  trap 'rm -rf "$dir"' EXIT
  cp Build/Monaco/package*.json "$dir/"
  npm ci --prefix "$dir" --ignore-scripts --no-audit --no-fund
  node Build/Monaco/build.mjs "$dir/node_modules"
  sh scripts/check-editors.sh
)
```

[构建脚本](../../Build/Monaco/build.mjs)按 [package.json](../../Build/Monaco/package.json) 校验直接依赖的版本，选择语言和编辑功能，并将脚本、样式、图标以及 Worker 打入 HTML。[资源检查](../../scripts/check-editors.sh)会从两套编辑器各自的锁文件重新安装依赖，在临时目录生成资源并逐字节比对 HTML 和许可声明。升级依赖时一并审阅锁文件与生成文件的变化。

## 运行时

- [MonacoHost](../../Sources/MonacoHost.swift) 在窗口首次显示源码时创建非持久 WKWebView。同一窗口的多个分屏共享这个视图，命中区域避开标题、分隔条和终端。独立文件面板单独管理自己的视图。
- 每个源码标签有独立模型。切换时保存光标和滚动位置，Swift 按 UTF-16 增量同步草稿。显式保存或切到预览时核对全文。
- 每窗口最多缓存 16 个隐藏模型。关闭标签会移除对应模型。所有源码区域隐藏 20 秒后释放共享视图及模型。重新显示时从原生草稿恢复，撤销历史只在模型存活时保留。
- 内容通过 WebKit 参数传入。内容安全策略限制脚本、Worker 和资源来源。运行时无需 HTTP 服务、远程脚本、扩展或语言服务器。语言按扩展名选择，未知格式以纯文本处理。

## 本地设置

主题、字体和背景跟随全局外观。以下 [`settings.jsonc`](CONFIGURATION.md#数据目录) 片段将常规缩进设为两格、Swift 缩进设为四格，并关闭根据文件内容自动检测缩进。

```jsonc
{
  "editor": {
    "tabSize": 2,
    "detectIndentation": false,
    "wordWrap": "on",
    "[swift]": { "editor.tabSize": 4 }
  }
}
```

自动换行选「默认」时沿用 `editor.wrapLines`。指定列使用 `editor.wordWrapColumn`，默认 80。编辑器附加按键和生效条件保存在 `keybindings.jsonc` 的 `editor.rules`，应用与终端的按键冲突规则见[快捷键管理](KEYBINDINGS.md)。手动修改后用 ⇧⌘, [重新加载配置](CONFIGURATION.md)。

## 格式化

在可编辑的源码区按 **⌘⌥L**，或使用右键菜单。无选区时处理全文，单个连续选区会作为独立片段传给格式化器，建议选中完整的语法单元。按 **⌘Z** 可一步撤销，按 **⌘S** 保存。

内置 JSON / JSONC、HTML / HTM、CSS / SCSS / Less 三组格式化能力，使用 Monaco 随附的语言服务。当前窗口按需创建格式化 Worker，空闲 20 秒后释放。

其他格式可在「设置 → 编辑器 → 格式化」填写外部命令，或将以下 `formatters` 数组合并到 `settings.jsonc` 顶层。

```json
{
  "formatters": [
    "go = gofmt",
    "js,jsx,ts,tsx = prettier --stdin-filepath {target}",
    "py = ruff format -"
  ]
}
```

- 外部规则优先于内置规则。工具需自行安装，可填写绝对路径，带空格的参数用引号包裹。Nomoo 以源文件所在目录为工作目录，直接启动程序，命令不经过 Shell。
- 标准输入是 UTF-8 草稿或选区，标准输出只应包含替换文本。`{target}` 展开为源文件绝对路径。仅使用可信工具和项目配置，避免直接写入文件的参数。
- 外部命令超时为 10 秒，输入、输出各限 1 MiB。命令失败或等待期间草稿已修改时丢弃结果。

按改动选择[编辑器测试](TESTING.md)，覆盖菜单与快捷键、格式化、切换分屏和模型释放。
