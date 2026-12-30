# Markdown 预览与富文本编辑

[English](../../Build/Markdown/README.md) · 简体中文 · [文档导航](INDEX.md)

Markdown 默认打开预览，点击编辑进入 Milkdown 富文本模式。标题导航和可视化编辑使用同一份文档。切到源码时由 [Monaco](MONACO.md) 接手。

## 重建资源

常规应用构建直接复制 `Sources/NomooMarkdown.html` 和 `Sources/MarkdownNotices.txt`，无需 Node.js。修改编辑器或升级依赖时，在仓库根目录用 Node.js 和 npm 重新生成这两个文件。

```sh
(
  set -eu
  mkdir -p .build
  dir=$(mktemp -d "$PWD/.build/markdown.XXXXXX")
  trap 'rm -rf "$dir"' EXIT
  cp Build/Markdown/package*.json Build/Markdown/build.mjs Build/Markdown/editor.* "$dir/"
  npm ci --prefix "$dir" --ignore-scripts --no-audit --no-fund
  (cd "$dir" && node build.mjs)
  sh scripts/check-editors.sh
)
```

[构建脚本](../../Build/Markdown/build.mjs)使用 esbuild 将 Milkdown、CommonMark、GFM、编辑历史和样式打包为单个 HTML，并按实际打入的模块汇总许可声明。[资源检查](../../scripts/check-editors.sh)在临时目录重建两套编辑器，逐字节比对 HTML 和许可声明。升级依赖时一并审阅锁文件与生成文件的变化。

## 运行时

[DocumentPane](../../Sources/DocumentPane.swift) 在显示预览时按需创建非持久 WKWebView。文档通过 WebKit 参数传入。内容安全策略只允许指定哈希的内置脚本和内联样式，禁止网络资源、子页面和表单。链接交由原生打开规则处理。

切换标签或工作台时短暂保留预览，快速切回可直接复用。释放编辑中的预览前，原生层先确认未同步的输入。切换源码或关闭标签时拆除预览，草稿、保存和冲突检查由 Swift 负责。

按[测试指南](TESTING.md)运行工作区测试的 `--links` 与 `--editor-close` 模式，分别检查标题导航、源码切换、草稿恢复和关闭时的输入同步。
