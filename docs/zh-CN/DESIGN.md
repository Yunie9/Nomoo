# Nomoo 界面设计规范

[English](../DESIGN.md) · 简体中文 · [文档导航](INDEX.md)

本文供界面贡献者使用。新增窗口、标签页或控件时，先按用户要完成的操作选用现有组件，再核对[交互与可访问性](#5-交互和可访问性)和[页面验收清单](#6-新增页面验收)。日常操作见[使用手册](USAGE.md)。

## 1. 选择页面与组件

| 用户要做什么 | 页面形态 | 首选实现 |
|---|---|---|
| 持续操作终端、阅读或编辑文件 | Desk 内的 Tab，可移动、分屏 | [WorkspaceWindow](../../Sources/WorkspaceWindow.swift)、[DocumentPane](../../Sources/DocumentPane.swift) |
| 查找终端内容 | 当前终端内的搜索栏，窄分屏下分两行 | [TerminalSearch](../../Sources/TerminalSearch.swift) |
| 浏览目录、快速打开、查找最近文件 | 统一的文件面板（Files），共用查询、选择和文件详情 | [FileToolsController](../../Sources/FileToolsController.swift)、[FileSearch](../../Sources/FileSearch.swift) |
| 选择并执行命令 | 附着到当前窗口的命令面板 | [QuickNavigation](../../Sources/QuickNavigation.swift) |
| 处理通知和状态 | 按需打开的辅助窗口，使用原生标题栏和关闭按钮。⌘W 或 Esc 关闭并恢复原焦点，跳转后聚焦目标 | [ActivityPanel](../../Sources/ActivityPanel.swift) |
| 管理设置、工作区历史，查看使用指南 | 辅助窗口 | [AppearanceSettings](../../Sources/AppearanceSettings.swift)、[WorkspaceHistoryWindow](../../Sources/WorkspaceHistoryWindow.swift)、[ApplicationHelp](../../Sources/ApplicationHelp.swift) |
| 输入简短内容、确认操作或提示错误 | 优先附着到所属窗口的 sheet | [NomooAlert](../../Sources/WindowGlass.swift)，错误使用 NomooAlert.reporting |
| 选择文件、目录、颜色或目标应用 | macOS 系统选择器 | 保留系统材质、键盘行为与权限提示 |

文件和活动面板默认使用辅助窗口。用户可以选择「在标签页中打开」。工具标签共用面板内容，遵循普通标签的布局、聚焦和关闭规则。点击外部或跳转时保留标签。

活动、工作区历史和文件面板均非模态。点击窗外直接关闭，点击事件继续送达目标，关闭时不抢回原焦点。子窗口和确认表单不触发外部关闭，未保存的编辑仍需确认。Esc 和 ⌘W 关闭后恢复原焦点。

背景和列表选中样式由 [WindowGlass.swift](../../Sources/WindowGlass.swift) 维护。[WorkspaceSidebar.swift](../../Sources/WorkspaceSidebar.swift) 管理侧栏条目，[WorkspaceChrome.swift](../../Sources/WorkspaceChrome.swift) 提供状态标记和悬浮效果。[PaneViews.swift](../../Sources/PaneViews.swift) 负责分屏、Tab 标题和拖放。[WorkspaceWindow.swift](../../Sources/WorkspaceWindow.swift) 负责窗口交互和状态协调。外观值来自 [GlassPreferences](../../Sources/AppearanceSettings.swift) 与全局内容样式。下文数值供核对实现使用。新增页面复用组件，缺少共用能力时优先扩展相应组件。

## 2. 窗口和玻璃

- 「设置 → 外观」（Settings → Appearance）统一控制配色。[`settings.jsonc`](CONFIGURATION.md#数据目录) 的 `appearance.colorMode` 支持 `dark` 深色（Dark，默认）、`light` 浅色（Light）和 `system` 跟随系统（Follow System）。主窗口、辅助窗口、终端、Monaco、Markdown 和 HTML 预览应同步响应。
- macOS 开启「降低透明度」（Reduce Transparency）或「增强对比度」（Increase Contrast）时，使用不透明背景，停用壁纸、模糊和染色。通过 `WindowGlass.display` 统一处理，保留用户的玻璃配置。文字、图标和选中态使用语义色，避免假设背景始终为深色。
- 每个窗口一层连续背景，覆盖标题栏、四角和内容。主窗口沿用 WorkspaceContentView 的 WindowGlass。辅助窗口设置好最终 contentView 后调用一次 `WindowGlass.install(in:)`。刷新列表、切换页面时只替换业务内容，保留背景。
- 自绘窗口使用 `.fullSizeContentView`，标题栏透明、无额外横线。背景铺满 bounds，普通正文对齐 `safeAreaLayoutGuide`。仅有意合并顶栏的工具区可进入标题区，必须避开红绿灯。主窗口顶部空白区域均可拖动窗口，包括顶排标签栏的空隙。拖动标签用于调整布局。收起侧栏时隐藏侧栏按钮和悬浮响应区，保留顶部空白区域的拖窗能力。单栏与分屏的标签栏仅为窗口控制按钮留出空间。
- 窗口透明度、窗口模糊、背景图、图片透明度、图片模糊和染色统一响应设置预览与配置重载。无背景图时仍支持独立窗口透明度和模糊。禁止另设页面主题、硬编码壁纸、整页纯色遮罩以及每行、每个 Tab 各自模糊。
- 表格、滚动容器、文本宿主和 WebView 默认透出共用背景。使用细分隔线、留白和低透明度高亮区分层级。系统输入框、按钮、原生焦点环可保留控件自身材质。遵循系统辅助功能设置，优先保证对比度与键盘可见性。
- 窗口只在需要时创建，复用已解码的背景图。关闭后释放短期视图、搜索任务和观察关系。状态更新不创建终端或 WebView，调色不重启会话、不重置滚动位置。

### 新辅助窗口接入示例

以下代码在 MainActor 中执行。窗口由所属控制器持有。普通列表或表单放在 body 中，NSAlert 和系统选择器不套用此模板。

```swift
let panel = AuxiliaryWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 360),
                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
panel.isReleasedWhenClosed = false
panel.title = localized("Workspace History")
WindowGlass.install(in: panel)
guard let content = panel.contentView else { return }
let body = NSView()
body.translatesAutoresizingMaskIntoConstraints = false
content.addSubview(body)
let safe = content.safeAreaLayoutGuide
NSLayoutConstraint.activate([
    body.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
    body.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
    body.topAnchor.constraint(equalTo: safe.topAnchor),
    body.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
])
panel.present(from: NSApp.keyWindow)
```

## 3. 视觉层级

单位为 macOS 逻辑点。优先使用系统控件的固有尺寸，支持窗口缩放、中英文长度差异和 Retina 显示。

| 元素 | 基准 |
|---|---|
| 窗口轮廓 | 全尺寸内容窗口使用连续圆角 16，主窗口全屏为 0。背景和内容一起裁切 |
| 列表 | 常规左右留白 12–18，设置表单 24。分组通过间距和次级标题区分，避免连续嵌套卡片 |
| 选中行 | 复用 GlassListRow，labelColor 12% 叠加、圆角 8，按可见宽度绘制。带组标题时设置 itemHeight，仅高亮条目 |
| 标题与说明 | 系统字体。Workspace 13、Desk 和主区 Tab 12、侧栏 Tab 和辅助说明 11。主文字 labelColor，说明 secondaryLabelColor。终端与文件正文使用全局内容字体 |
| 图标 | SF Symbols，内容图标与标题同字重。状态图标 11 pt Medium，未读圆点 6 pt。保留足够点击区域 |
| 动效 | 复用 HoverFade，进入 90 ms、离开 120 ms，无等待。快速反向时撤销过期隐藏动作，减少动态效果时直接切换 |

**列表的四种情况**

1. 有数据时从安全区域顶部排列。组标题独立于行选中区域，计数按当前筛选结果计算。
2. 无数据时在可用内容区水平、垂直居中，使用一个低亮度符号和简短说明，有明确下一步时给一个入口。
3. 搜索无结果时保留查询与输入焦点，支持清空筛选。加载中与空结果分开表达。
4. 加载失败时说明受影响对象和可行操作，保留输入或草稿。不可恢复操作在执行前说明范围。只读状态保留可浏览内容，标题明确标注只读，禁用写操作并说明原因。

## 4. 导航、选中和状态

侧栏按 Workspace → Desk → Tab 组织。Pane 和 Split 属于布局。Workspace 可选关联根目录，Desk 不绑定目录。详情见[工作区根目录](WORKSPACE-ROOT.md)。

每个 Desk 独立区分两类标签页。切换 Desk 或窗口时，各 Desk 保留自己的焦点记录。

- **常显标签页（Always Visible Tabs）** 包括该 Desk 上次聚焦的 Tab、已设置状态（含「空闲」）的 Tab 和有未读通知的 Tab。满足多项时只显示一行。
- **普通标签页（Regular Tabs）** 指其余 Tab。其他分屏中可见的 Tab 也可能属于这一类。

**展开时**按原顺序列出常显标签页。点击 `+N` 才显示普通标签页，收起后再展开恢复精简列表。仅有一个 Tab 的 Desk 也能手动收放。右键菜单提供对应操作。

| 操作 | 鼠标 | 当前 Desk 默认快捷键 |
|---|---|---|
| 显示或隐藏普通标签页 | 标题右侧点击 `+N` 显示全部，原位点击 `−N` 隐藏普通标签页。Desk 收起或普通标签页数量为零时不显示按钮 | ⌃⌘]（`toggleDesk`），有普通标签页时可用，收起时直接展开全部 |
| 整组收起或展开 | 双击 Desk 标题会同时选中该 Desk，点击左侧箭头则保留当前选择 | ⌃⌥⌘]（`toggleDeskDisclosure`） |

「设置 → 通用」提供两个独立选项，默认均开启。对应的[配置项](CONFIGURATION.md)在 `settings.jsonc` 的 `sidebar` 分组中。

- **自动收起**（`sidebar.autoCollapseSingleVisibleTab`）。仅有一个常显标签页时自动收起，出现第二个时自动展开。手动展开后，侧栏刷新时保持展开。手动收起的 Desk 保持收起。
- **内联显示**（`sidebar.inlineSingleVisibleTab`）。Desk 收起且仅有一个常显标签页时，在 Desk 标题旁以次级亮度显示该 Tab 标题。两者的显示文本相同时只绘制一个标题，悬浮提示仍保留 Tab 原始标题。分别保留两者的状态图标，Tab 未读点独立显示。铅笔、关闭按钮和双击标题作用于 Desk，右键菜单的 Tab 子菜单操作标签页。

收起 Workspace 或 Desk 时汇总未读 Tab 数，内联行直接显示 Tab 的未读点。侧栏收放不改变主区布局、Desk 和 Tab 的循环切换顺序或会话生命周期。

**侧栏数字导航**按当前窗口的侧栏顺序，从上到下为前九个目标分配 ⌘1–9。展开的 Desk 下每个列出的 Tab、收起的 Desk（含内联行）各占一个编号。跳到收起的 Desk 时恢复上次焦点并保持收起。跳过 Workspace 标题、收起的 Workspace 内的所有项目、展开的 Desk 标题和隐藏的普通 Tab。滚动或隐藏侧栏不改变编号。⌃⌘1–9 独立按 Workspace 顺序编号。

| Tab 状态 | 主区标题与内容图标 | 侧栏独立 Tab 行的标题与内容图标 |
|---|---|---|
| 未展示 | 次级亮度，常规字重 | 次级亮度，常规字重 |
| 正在展示，未聚焦 | 正常亮度，加粗，无边框 | 次级亮度，常规字重 |
| 正在展示，已聚焦 | 正常亮度，加粗，柔和灰色圆角底 | 正常亮度，常规字重，左侧强调色短竖线 |

- Workspace 和 Desk 选中时标题与图标同步加粗提亮。当前 Desk 的整组允许淡色高亮。Workspace 展开箭头常显，Desk 的收放箭头悬浮出现。
- 主区标签栏保留全部 Tab，展示类型图标、标题、选中和聚焦效果，不显示业务状态或未读点。每个 Pane 独立横向滚动，标签随标题在 108–240 pt 范围内伸缩，优先压缩较长标题。最小宽度仍放不下时，为当前 Pane 的标签列表保留固定按钮，极窄时至少容纳一个完整标签。长标题尾部省略。切换时露出目标，后台更新不得打断手动滚动。
- 侧栏独立 Tab 行高 22，比 Desk 缩进 13，无层级连接线。左侧图标有状态时显示状态，否则显示内容类型。点击该图标可编辑状态。
- 侧栏状态图标独立着色，未读用单独的系统强调色圆点。悬停和辅助功能提示提供完整标题与状态。标为已读不清除状态。
- 未保存的文件在主区和侧栏可见的 Tab 标题前显示 `•`，提示和辅助功能名称带「已修改」（Edited）。窗口同步设置 `isDocumentEdited`。该标记不写入标题，不改变侧栏常显条件，独立于状态和未读点。
- 自动标题优先简化可识别的终端标题。本机路径显示 Shell 名和末级目录，远程路径保留用户与主机，识别到带路径的 Codex、OpenCode 标题时可只显示程序名。悬停查看原始标题。手动标题、文件名、固定标题和仅目录模式保持原样。
- 侧栏和活动分组复用 StatusAppearance。运行中用波形，空闲用月牙，等待用沙漏，完成用对勾，失败用斜杠闪电，警告用三角，自定义用标签。内置状态显示本地化名称，保留用户自定义原文。详见[通知与状态](NOTIFICATIONS.md)。

## 5. 交互和可访问性

- 优先复用现有菜单、可配置快捷键和原生控件。每个主要操作有可发现的鼠标入口。悬浮操作也能用菜单或键盘完成。编辑靠内、关闭靠外，隐藏时不拦截点击。
- 浮层打开时将焦点放在首要输入项，方向键选择、Return 执行、Esc 取消。取消后回到原输入位置，跳转成功后聚焦目标。后台更新不夺取焦点。
- 关闭终端与退出应用沿用现有确认和重复快捷键规则。永久删除、丢弃未保存内容、强制终止要明确风险，不能套用普通关闭的默认确认。保留输入法组合输入和终端按键透传。
- UI 文案、工具提示、无障碍名称通过 localized 提供中英文。图标按钮须有可读名称，状态避免仅靠颜色表达。内容文字和用户标题不翻译。
- 每个 Pane 的标签栏向辅助功能提供独立的 Tab 组。选中表示该 Pane 正在展示此 Tab，激活时切换到对应分屏和 Tab。终端按需提供当前可见文字和 UTF-16 范围。查找历史交给 Ghostty，避免复制整份滚动缓冲区。
- 文件工具栏、菜单和快捷键使用同一份文档能力判断。Quick Look 和加载失败页保留「在外部应用中打开」（Open in External App）与「打开方式…」（Open With…），禁用无法执行的保存和预览切换。切换语言时保留 Files 的查询和选中项。
- 磁盘文件与编辑时的版本冲突时保留草稿，提供「另存为新文件」（Save as New File）。在同一目录成功创建副本后，原 Tab 转到副本，保留 Tab ID，后续保存写入副本。取消或写入失败时保留编辑内容，不能覆盖外部修改。

### 自动推导

相同的有效输入与文件系统结构应产生相同的结果。提供查看依据、手动指定和恢复自动的入口。推导失败时说明原因，允许无结果。推导不得改变现有会话、加载项目代码或启动后台索引。参见[工作区目录](WORKSPACE-ROOT.md)和[自动标题](WORKSPACE-ROOT.md#自动标题)。

### 快捷键提示

高频操作应有可发现的键盘入口。在 [`NomooShortcuts`](../../Sources/FileEditorPreferences.swift) 注册动作、默认键位和本地化名称。主窗口菜单、命令面板和快捷键共用可用条件与执行逻辑。辅助窗口的局部绑定只在该窗口生效，优先保留输入法、文本编辑和窗口关闭行为。默认键与用户已有绑定冲突时保留用户绑定。详见[快捷键说明](KEYBINDINGS.md)。

| 位置 | 显示规则 |
|---|---|
| 文件面板、命令面板、活动、工作区历史 | 使用底部 [`ShortcutHint`](../../Sources/WindowGlass.swift)。仅显示当前能执行的操作。没有结果时隐藏选择、打开提示。编辑器持有焦点时保留 Return 换行 |
| 编辑器工具栏 | 在同一行按宽度切换图标、文字和快捷键。仅在可编辑且支持格式化的源码中显示格式化提示 |
| 侧栏 | 按下对应修饰键时显示导航编号和底部操作提示，松开时隐藏。⌘1–9 沿用行首缩进，工作区键位和较长的自定义组合显示在行尾。编号与跳转共用同一套规则 |
| 终端正文与 Tab 标题 | 不增加常驻提示。只有当前 Tab 的关闭按钮提示当前关闭键。分屏操作提示跟随焦点 |
| 确认框 | 使用原生按钮。只在真实的默认操作上显示回车。取消按钮显示 Esc 或实际可用的关闭键 |

- 固定导航键使用系统符号。可配置动作从 `NomooShortcuts.current` 读取，改键或重新加载后刷新，解绑后隐藏。保持键位和名称完整，空间不足时按优先级减少提示。
- 悬浮提示复用 AppKit 的 `toolTip`，默认等待 220 ms，尊重用户已有设置。按钮可调用 `NomooShortcuts.tooltip(localized("Split Right"), "splitRight")`。标题和无障碍名称保留操作名，路径、用户标题、状态和未读说明也应保留。

### 关闭与焦点

| 窗口 | 关闭键（默认 ⌘W）与 Esc | 关闭后的焦点 |
|---|---|---|
| 设置、工作区历史、活动 | 关闭当前辅助窗口 | 回到打开前的窗口和可见输入控件。重新打开工作区或跳转成功时跟随目标 |
| 文件面板、快速打开、最近文件 | 走原生关闭请求，先处理未保存修改 | 取消保存提示时留在编辑器，关闭后回到来源分屏，打开文件时聚焦目标 |
| 命令面板 | 仅取消当前 sheet | 取消回原输入位置，确认后执行命令 |
| 重命名、状态、保存、删除等确认框 | 触发明确指定的取消或保留操作，不能穿透到父窗口 | 留在所属窗口。永久删除默认取消 |
| 终端关闭、应用退出确认 | Esc 取消。再次按原关闭或退出快捷键按既有规则确认，忽略自动重复 | 取消保留原会话 |

新增辅助窗口复用 [WindowGlass.swift](../../Sources/WindowGlass.swift) 的 AuxiliaryWindow.present(from:) 或 AuxiliaryPanel。通过 NomooAlert.addCancelButton 指定安全按钮，避免按翻译后的文字猜测操作。关闭快捷键读取 closeFocusedItem 配置。组合输入时 Esc 优先交给输入法。系统文件、应用和颜色选择器保留 AppKit 原生行为。

## 6. 新增页面验收

按改动范围选取相关检查。涉及外观时，请查看应用实际渲染的完整窗口。

- [ ] 说明沿用的页面形态和共享组件。默认外观与自定义壁纸、高对比染色各看一次，预览或重载时已打开窗口同步变化。
- [ ] 检查浅色、深色和跟随系统切换，核对降低透明度、增强对比度和减弱动态效果（Reduce Motion）下的显示与交互。
- [ ] 检查完整窗口四角和标题栏。无黑条、直角断层、重复背景或控件遮挡。原生标题栏需查看完整窗口，单独的 contentView 截图无法覆盖系统标题及红绿灯。
- [ ] 覆盖空状态、第一行、选中与失焦、滚动后末行。无不透明灰块，组标题不被选中，右侧圆角完整。
- [ ] 检查最窄支持宽度、中英文、长标题、悬浮和键盘焦点。验证打开、取消、再次打开，终端输入和原会话正常。
- [ ] 使用 VoiceOver 核对名称、选中状态和激活目标。中文输入法有候选时，检查 Esc 优先取消组字，确认键不误开文件、不关闭窗口。
- [ ] 按[日常测试](TESTING.md)选相关功能测试。在 PR 中附上受影响页面的脱敏截图或实际检查结果，说明未覆盖的场景。
