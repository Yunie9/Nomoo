# 测试指南

[English](../../Tests/README.md) · 简体中文 · [文档导航](INDEX.md)

从仓库根目录运行命令。先做基础检查，再根据改动选择相关用例。图形测试需要已登录的 macOS 桌面。涉及键盘和焦点时请解锁屏幕并串行运行，避免其他窗口接走输入。

## 基础检查

| 场景 | 命令 | 检查范围 |
|---|---|---|
| 文档或工程元数据 | `sh scripts/ci.sh --static` | 本地链接、脚本语法、工程配置、许可清单 |
| 应用或 CLI | `sh scripts/ci.sh` | 包含静态检查，另测引擎检出与缓存异常、发行标签、CI 产物收集、CLI 构建与离线帮助、开发版和正式版的数据路径与 CLI 路由、终端标题、快捷键、配置、工作区持久化、排队清除终端输出和 zsh 历史 |
| 离线编辑器 | `sh scripts/check-editors.sh` | 使用 Node.js 和 npm 重建 [Monaco](MONACO.md) 与 [Milkdown](MARKDOWN.md)，比对网页和许可声明 |

基础检查无需启动 Nomoo 或编译 GhosttyKit。首次构建可能需要联网下载依赖，工具链见[开发指南](DEVELOPMENT.md)。

## 应用与 CLI

先按[打包指南](Packaging.md)生成开发包。运行 `sh Tests/package.sh` 验证解压后的 CLI，并在临时副本中确认校验文件、清单或终端默认配置损坏时会被拒绝。

以下套件从包内启动独立的测试实例，使用临时状态与专用连接。不要将测试命令指向个人会话。

```sh
app=.build/releases/Nomoo-latest-dev/Nomoo.app
python3 Tests/workflows.py "$app/Contents/MacOS/Nomoo" "$app/Contents/Helpers/nomoo"
```

将上例中的 `workflows.py` 替换为对应脚本即可复用相同的两个参数。

| 脚本 | 覆盖范围 |
|---|---|
| [workflows.py](../../Tests/workflows.py) | ID 与元数据、会话定位、后台任务、通知与跨窗口跳转 |
| [cli_control.py](../../Tests/cli_control.py) | 路径简写、批处理、关闭期间的查询和操作、重复关闭、终端访问限制与输出保存开关 |
| [workspace_recovery.py](../../Tests/workspace_recovery.py) | 归档与重开中断、归档不可写时保留前台任务、最后一个工作区归档后的替代工作区、写锁、保存失败、重试与冷启动 |
| [quit_recovery.py](../../Tests/quit_recovery.py) | 退出时保存失败、保留输入、重试和快速退出 |
| [layout_cli.py](../../Tests/layout_cli.py) | 分屏、跨工作台移动、文件别名冲突 |
| [keybindings.py](../../Tests/keybindings.py) | 快捷键覆盖、冲突与恢复 |

终端读写和外观测试接收整个应用包路径。启动焦点测试自行读取固定的开发包路径，`--open-folder` 还会检查首次通过 Finder 打开目录时的工作区归属。

```sh
app=.build/releases/Nomoo-latest-dev/Nomoo.app
python3 Tests/terminal_cli.py "$app"
python3 Tests/appearance.py "$app"
swift Tests/StartupFocus.swift --open-folder
```

恢复测试会主动中断其创建的进程，终端测试会短暂挂起专用实例以检查超时。通知测试只覆盖站内行为，系统横幅、权限被拒和点击回跳需另行实机验证。

## 文件、快捷键与编辑器

下列脚本在图形会话中编译并运行独立测试，无需打包应用。

| 命令 | 覆盖范围 |
|---|---|
| `sh scripts/test-file-panel.sh` | 相对路径与隐藏文件搜索、多选、复制、重命名、取消移到废纸篓、文件详情与窄窗布局、语言切换、外部应用选择、输入组合与保存 |
| `sh scripts/test-editor-menu.sh` | 中英文菜单和离线指南、快捷键修改和重置、编辑器与分屏按键冲突 |
| `sh scripts/test-format.sh` | 内置及外部格式化、选区、撤销、超时与草稿保护，安装了 gofmt 时也测 Go |

单独检查编码、换行、文件引用、冲突副本与异步保存时运行以下用例。`Tests/Fixtures/FileMarkdown.swift` 只用于原生 Markdown 回归用例，应用内富文本使用 Milkdown。

```sh
mkdir -p .build
swiftc -parse-as-library Sources/WindowGlass.swift Sources/File*.swift Sources/QuickNavigation.swift \
  CLI/Shared/WorkspaceRootResolver.swift Sources/WorkspaceState.swift Sources/DocumentPane.swift \
  Sources/MonacoHost.swift Tests/Fixtures/FileMarkdown.swift Tests/FileToolsSmoke.swift -o .build/file-tools-smoke
.build/file-tools-smoke
```

以下用例使用真实 WebKit 模拟进程终止回调，并让第一次空闲回收确认失败。检查已同步草稿、重试回收和重新加载。

```sh
mkdir -p .build/monaco-smoke
cp Sources/NomooCode.html .build/monaco-smoke/
swiftc -parse-as-library Sources/WindowGlass.swift Sources/File*.swift Sources/QuickNavigation.swift \
  CLI/Shared/WorkspaceRootResolver.swift Sources/WorkspaceState.swift Sources/DocumentPane.swift \
  Sources/MonacoHost.swift Tests/Fixtures/FileMarkdown.swift Tests/MonacoLifecycleSmoke.swift -o .build/monaco-smoke/check
.build/monaco-smoke/check --idle
```

单独检查双 Shift 手势、目录推导、搜索范围切换、跨项目相对路径和绝对路径匹配、命令面板与回车执行时运行以下用例。

```sh
mkdir -p .build
swiftc -parse-as-library CLI/Shared/WorkspaceRootResolver.swift Sources/FileSearch.swift Sources/QuickNavigation.swift \
  Sources/WindowGlass.swift Sources/FileLocalization.swift Sources/FileEditorPreferences.swift \
  Sources/FileLocation.swift Sources/FileReference.swift Tests/QuickNavigationSmoke.swift -o .build/quick-navigation
.build/quick-navigation
```

## 工作区与终端交互

[WorkspaceSmoke](../../Tests/WorkspaceSmoke.swift) 使用专用应用入口。下面的命令运行 `--sidebar`，可将 `mode` 改为表中的其他模式。已有上游 GhosttyKit 时可设置 `NOMOO_GHOSTTYKIT` 指向该 `.xcframework`，否则按[开发指南](DEVELOPMENT.md)准备完整工具链。

```sh
(
  set -eu
  mode=--sidebar
  work=$(mktemp -d /tmp/nomoo-workspace.XXXXXX)
  kit=${NOMOO_GHOSTTYKIT:-$(sh scripts/build-upstream-ghosttykit.sh)}
  NOMOO_ENGINE=upstream NOMOO_GHOSTTYKIT="$kit" NOMOO_WORKSPACE_SMOKE=1 \
    NOMOO_APP_PATH="$work/Nomoo.app" sh scripts/build.sh
  echo "$work/result.txt"
  "$work/Nomoo.app/Contents/MacOS/Nomoo" "$work/result.txt" "$mode"
  cat "$work/result.txt"
)
```

| 模式 | 重点 |
|---|---|
| `--tool-tabs` | 工作区排序、工作台与标签跨工作区移动、展开收起不选中、双击侧栏空白处、侧栏空白处拖动新建工作台、面板转标签、保留查询、分屏和快照恢复 |
| `--split-guards` | 标签宽度、溢出菜单、排序、边缘滚动与取消、中央与四边落点。目标缺失、模拟输入法组字、弹窗、空间不足时保留原有标签与焦点 |
| `--sidebar`、`--buttons` | 常显与普通标签、双击工作区和工作台标题、收起与内联、数字键提示、状态与未读、自动标题、窄分屏、标签焦点、关闭确认 |
| `--activity`、`--context` | 通知与状态、搜索、已读、定位、快捷键、终端环境中的 ID |
| `--navigation`、`--links` | 前进后退、文件搜索、跨行路径、右侧打开、Markdown 与 HTML 预览及源码切换 |
| `--file-io`、`--editor-close`、`--closing-edits` | 文件复用、冲突另存、切换时的读取、关窗快照准备后到达的 Monaco 输入、取消关闭与保留草稿的保存 |
| `--monaco`、`--lifetime` | 多分屏焦点与撤销、模型淘汰、后台终端输出、隐藏和关闭后的资源释放 |
| `--config-reload`、`--settings`、`--appearance` | 配置重载与回退、菜单改绑、语言切换、外观实时更新 |
| `--mac-integration` | Finder 路径处理、双语指南内容与滚动、帮助窗口焦点、外观和辅助功能选项、窗口恢复 |
| `--terminal-search`、`--clear` | 搜索历史、焦点恢复、Ctrl+L 后保留滚动历史及未提交输入 |
| `--resize`、`--resize-split` | 双行提示符、窗口与分屏尺寸变化、实际列数与缓冲区 |
| `--close-recovery`、`--shutdown` | 归档期间其他工作区的终端访问、归档历史与窗口布局写入失败、关闭重试、终端优雅停止、超时和会话隔离 |
| `--grid`、`--visibility` | 多分屏布局、终端可见性与后台输出 |

每次运行使用独立报告目录。失败时查看命令打印的 `result.txt` 路径。`awaiting_activation` 表示仍在等待窗口激活，`activation_unavailable` 表示测试未取得前台焦点。提交问题前请从报告和截图中移除私有路径和终端内容。

检查原生输入（含私有剪贴板的多文件参数、临时图片与多行粘贴取消）时，将构建变量 `NOMOO_WORKSPACE_SMOKE=1` 换为 `NOMOO_INPUT_SMOKE=1`，运行生成的可执行文件时只传报告路径。检查真实 PTY 的输入、隐藏输出和释放时，改用 `NOMOO_TERMINAL_LIFECYCLE_SMOKE=1`，运行时无需参数，结果写到控制台。

修改界面后参照[界面设计规范](DESIGN.md#6-新增页面验收)检查实际渲染和交互。模拟输入事件无法替代真实输入法候选、VoiceOver、Finder 拖放和系统通知验收。
