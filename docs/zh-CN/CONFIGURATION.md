# Nomoo 配置

[English](../CONFIGURATION.md) · 简体中文 · [文档导航](INDEX.md)

## 数据目录

**Nomoo** 和 **Nomoo Dev** 可以同时运行。两个应用各自保存设置、工作区和终端输出，分别提供本机 CLI 连接。两者使用同一个 macOS 账户，因此修改项目文件、Shell 配置或外部工具会影响两边。

| 应用 | 配置 | 工作区与已保存的输出 |
| --- | --- | --- |
| Nomoo 正式版 | `~/.config/nomoo/` | `~/Library/Application Support/Nomoo/` |
| Nomoo Dev 开发版 | `~/.config/nomoo-dev/` | `~/Library/Application Support/Nomoo Dev/` |

Xcode 和所有[本机开发包](Packaging.md#身份与版本)共用 Nomoo Dev 的目录。请在两个应用中分别设置隐私选项。

## 配置文件

设置窗口会直接写入当前应用配置目录中的文件。手动修改后按 **⇧⌘,** 重新加载。三个文件全部通过校验后才更新运行中的设置。外部文件已变化时，应用会拒绝覆盖，请先重新加载。

启动时如果应用设置或快捷键文件损坏，导致无法读取隐私设置，Nomoo 暂时关闭终端 CLI 访问和终端输出保存。此时更改可用的 Ghostty 选项或主题不会重新开启这两项。修好文件后重新加载，Nomoo 才会采用文件中的隐私设置。正常运行期间重载失败会保留上一次生效的配置。

| 文件 | 用途 |
|---|---|
| [settings.jsonc](../schemas/settings.schema.json) | 应用、工作区、侧栏、终端行为、外观、编辑器、通知、隐私、打开方式与格式化 |
| [keybindings.jsonc](../schemas/keybindings.schema.json) | 应用快捷键与编辑器附加规则 |
| `ghostty.conf` | Ghostty 原生配置，独立于个人 Ghostty 目录 |
| `assets/wallpaper.png` | 自定义背景图 |

两份 JSONC 文件支持注释和尾逗号。上表链接是可在编辑器中关联的本地 JSON Schema。校验快捷键冲突和外部命令仍以 Nomoo 为准。

## 设置

下面是 `settings.jsonc` 示例。删除某个属性即可恢复内置默认值，空对象 `{}` 使用全部默认值。UI 通常只写入与默认值不同的项。修改已有单个值时尽量保留原格式，增删属性、数组或批量修改时可能重新排版，注释移至文件开头。

```jsonc
{
  "language": "zh-Hans",
  "sidebar": { "autoCollapseSingleVisibleTab": false },
  "terminal": { "shutdownSeconds": 8 },
  "appearance": { "colorMode": "system" },
  "font": { "size": 15 },
  "editor": {
    "tabSize": 2,
    "[swift]": { "editor.tabSize": 4 }
  },
  "formatters": ["swift = swift-format"],
  "privacy": { "allowTerminalCLI": false }
}
```

`appearance.colorMode` 可选 `dark`（默认）、`light`、`system`。深浅色影响主窗口、辅助窗口、终端默认调色板、Monaco 和文件预览。手工指定的 Ghostty 颜色和导入的主题优先。系统开启「降低透明度」或「增强对比度」时，窗口临时停用壁纸、染色和模糊，原设置留在文件中。

`openWith.openCommands` 和 `formatters` 为字符串数组，仅填写可信命令。全局字体、窗口外观与编辑器选项在设置页面修改。Ghostty 专用指令继续使用原生语法，手工编辑时保留注释与顺序。

## 终端与外观

在「设置 → 外观」统一调整字体、字号、行高、笔画和连字。终端、文件、侧栏和辅助窗口共用背景。即使没有设置图片，也可分别调整窗口透明度与模糊。图片拥有独立的不透明度和模糊设置。默认染色为 Graphite，选择 Clear 只会移除染色。调整时所有窗口实时预览。若窗口模糊接口不可用，Nomoo 会回退到系统材质。

在「设置 → 终端」调整光标、对比度与滚动。回滚容量默认 10 MB，调整后只影响新建终端。部分 TUI 会自行设置光标或接管滚动。重置终端设置会保留导入的主题和其他页面的设置。

「终端 → 输入与窗口」默认将 Option 作为 Alt，新窗口继承当前目录，选中文本自动复制到系统剪贴板。对应的 `ghostty.conf` 指令如下。

```ini
macos-option-as-alt = true
window-inherit-working-directory = true
copy-on-select = clipboard
```

新标签、工作台和分屏的目录继承可在「通用」中单独设置，详见[工作区目录](WORKSPACE-ROOT.md)。

### Ghostty 外观

在 **设置 → 外观 → 终端主题** 选择本机的 Ghostty 配置文件或主题文件。Nomoo 只读源文件，把校验通过的外观项写入 `ghostty.conf` 开头的标记区块。导入和恢复可即时生效。手动指令放在该区块之后，全局字体覆盖项最后应用。配置不递归加载 `config-file`。终端程序通过 OSC 访问系统剪贴板的权限保持关闭。

- 字体使用 `font-family`、`font-family-bold`、`font-family-italic`、`font-family-bold-italic` 和 6–72 的 `font-size`。
- 忽略主题的纯色背景。基础颜色使用 `foreground`、`cursor-color`、`cursor-text`、`selection-background` 和 `selection-foreground` 的六位 RGB。
- 自定义颜色表使用 `palette` 的 0–255 索引与六位 RGB。

选择实际包含颜色值的主题文件即可复用主题。

## 外部打开命令

在「设置 → 通用」配置 URL 和指定后缀的打开命令。以下示例分别把网页、源码和 Markdown 交给已安装的应用。

~~~text
url = /usr/bin/open -a "Google Chrome" {target}
.swift, .rs = code --goto "{target}:{line}"
.md = /usr/bin/open -a Typora
~~~

每行一条规则，行首 `#` 表示注释。后缀忽略大小写，优先最长匹配。`{target}` 为绝对路径或完整网址，省略时自动追加。`{line}` 缺省为 1。

使用绝对路径或 `PATH` 中的可执行文件。Nomoo 不解析 Shell 表达式、管道或别名。请只配置可信程序，避免把文件名或 URL 当作脚本执行。删除或注释规则即可恢复内置行为。

## 快捷键

`keybindings.jsonc` 采用七个分组。分组只决定存放位置，不改变快捷键优先级。原生命令填组合键或空字符串以解绑，移除属性可恢复默认。编辑器附加组合键使用 `editor.rules`，支持已有的 `when` 条件和两段按键。参见[快捷键管理](KEYBINDINGS.md)。

```jsonc
{
  "global": { "quickFile": "" },
  "desk": { "splitRight": "alt+cmd+r" },
  "editor": {
    "nomoo.format": "ctrl+alt+l",
    "rules": [
      { "command": "editor.action.commentLine", "key": "cmd+k cmd+c", "when": "editorTextFocus" }
    ]
  }
}
```

## 升级

**从旧开发包升级时**，请先退出仍使用正式版目录的旧开发包。Nomoo Dev 保留原目录中的文件，启动时使用独立数据。如需沿用设置，请先退出两个应用并备份已有文件，只将 `settings.jsonc`、`keybindings.jsonc` 和 `ghostty.conf` 复制到 `~/.config/nomoo-dev/`。工作区文件和终端历史留在原处。

每个应用都在各自的配置目录内迁移旧格式。首次迁移将旧 `settings.json`、`monaco.jsonc`、`wallpaper.png` 备份在 `backups/<UUID>/`，写入并读回新配置后，清理已备份且内容一致的旧普通文件。符号链接保留。旧编辑器规则与应用绑定冲突时，应用绑定优先，被跳过的规则在同一备份目录的 `conflicts.jsonc` 中。修正键位后将所需规则追加到 `editor.rules`，再重新加载。

要回退，请先退出对应的应用，另存新版配置和资源，再将备份中的旧文件复制回该应用的配置目录。不要将包含个人偏好和命令的备份提交到公共仓库。工作区、会话历史与运行数据继续单独存放。
