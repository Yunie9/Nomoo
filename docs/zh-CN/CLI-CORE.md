# ID 与调用上下文

[English](../CLI-CORE.md) · 简体中文 · [文档导航](INDEX.md)

[CLI 命令参考](CLI.md) · [分屏与布局](CLI-LAYOUT.md) · [终端操作](CLI-TERMINAL.md)

在 Nomoo 终端里运行以下命令。第一条显示当前终端所属的标签、分屏、工作台、工作区和窗口，第二条只取工作台 ID。

```sh
nomoo here --json
nomoo here --field deskId
```

## 选择目标

| 写法 | 适用场景 |
|---|---|
| `self` | 从发起命令的终端定位。例如 `nomoo desk set self --title Review` 修改该终端**现在所在**的工作台。即使你已切换到另一个工作台，后台脚本仍跟随原标签。 |
| `focused` | 查询此刻拥有键盘输入焦点的标签或它的父级，例如 `nomoo tab get focused --json`。如果输入焦点在设置窗口等其他位置，查询可能失败。 |
| 完整 ID | 脚本和跨终端操作首选。使用命令返回的 `id` 或关联字段，例如 `nomoo tab get "$tab" --json`。 |
| 短 ID | 手动使用 `get` 或 `focus` 时可输入 `shortId`。短名包含类型前缀和至少 6 个后续字符。同类型对象增加时，唯一前缀可能变长。 |
| 裸 UUID | 兼容旧脚本。建议在新脚本中使用带类型前缀的完整 ID。 |

`nomoo tab current` 跟随调用者，`nomoo tab get focused` 跟随输入焦点。从其他应用调用时通常没有 `self`，先用 `nomoo tree --json` 找到对象，再显式传入完整 ID。`workspace root` 是一个例外，未指定目标且缺少 `NOMOO_TAB_ID` 时会尝试查询当前焦点所在的工作区。

`self` 会校验调用方提供的实例、Tab 和会话身份。找不到调用上下文时返回 `NO_CONTEXT`，原目标失效时返回 `TARGET_GONE`，短名不唯一时返回 `AMBIGUOUS`。不要用焦点替换失效的目标，以免把输入发给另一个终端。

## 逻辑归属与屏幕布局

一个工作区（Workspace）包含多个工作台（Desk）。每个 Desk 对应一屏内容，一个标签页（Tab）只出现一次。布局由分屏节点（Split）和面板（Pane）组成。一个 Pane 可以容纳多个 Tab，同一时刻只显示其中一个。

`nomoo tree --json` 返回有序的对象数组。每项都有 `type`、`id`、`shortId`、`instanceId` 和 `windowId`。完整 ID 区分大小写，由类型前缀和 22 个字符组成。脚本应直接使用返回值。

| 类型 | 前缀 | 常用字段 |
|---|---|---|
| `window` | `win_` | `children` 是工作区 ID 列表。`selectedWorkspaceId`、`focusedTabId` 记录该窗口的选择，`focused` 表示当前是否为活动窗口。 |
| `workspace` | `ws_` | `children` 是 Desk ID 列表。`selectedDeskId` 记录选中项，`rootDirectory` 为手动关联的绝对路径或 `null`。 |
| `desk` | `desk_` | `workspaceId`、`focusedTabId`、`children`（按布局顺序排列的 Tab ID）、`layoutRootId`（一个 Pane 或 Split）。 |
| `split` | `split_` | `axis`、`ratio`、`children`。两个子节点分别指向 Pane 或 Split。 |
| `pane` | `pane_` | `children` 是本面板的 Tab ID 列表。`selectedTabId` 指向该区域选中的 Tab。 |
| `tab` | `tab_` | `workspaceId`、`deskId`、`paneId`、`kind`（`terminal`、`file`、`files` 或 `activity`），以及适用时的 `sessionId`、`path`。 |
| `session` | `ses_` | `tabId` 指向所属终端 Tab。同一标签重启终端后会获得新的会话 ID。 |

按工作的逻辑归属展示列表时，从 Desk 的 `children` 读取 Tab。要重建屏幕排列，从 `layoutRootId` 开始遍历，遇到 Pane 再读取标签顺序。要复用布局，可直接用 [`layout export` 和 `layout apply`](CLI-LAYOUT.md)。

### 选中、显示与焦点

两栏分屏可以同时有两个 `visible` 为真的 Tab。隐藏 Desk 内的面板也会保留自己的 `selectedTabId`。脚本按实际用途选择字段。

- `selected` 表示 Tab 在自身 Pane 中被选中。
- `visible` 表示该 Tab 在窗口当前工作区和 Desk 的布局中显示。窗口是否被其他应用遮挡不影响这个值。
- `focused` 表示 Tab 的终端、文件或工具视图正在接收键盘输入。Desk 的 `focusedTabId` 还会在切走后保留。
- `loaded` 表示终端、文件或工具视图已创建。`unread` 表示存在未读提示。查看列表不会启动未加载的终端。

`here` 的结果是调用 Tab 的对象，额外提供与 `id` 相同的 `tabId`。`here`、`tab get`、`session get` 等单项查询可返回终端报告的 `cwd`。批量查询不采集目录。可选字段可能缺省，例如文件标签没有 `sessionId`。

## 启动时的环境变量

Nomoo 启动终端时向子进程提供以下变量。已有进程的环境保持启动时的值，移动标签和修改工作区目录都不会重写它。

| 变量 | 含义 |
|---|---|
| `NOMOO_PROFILE` | Nomoo Dev 为 `dev`，正式版为 `release`。用于识别启动终端的应用及其[数据目录](CONFIGURATION.md#数据目录)。修改此变量不会切换应用。 |
| `NOMOO_INSTANCE_ID` | 当前 Nomoo 进程的 `app_` ID。应用重启后改变。 |
| `NOMOO_WINDOW_ID`、`NOMOO_WORKSPACE_ID`、`NOMOO_DESK_ID` | 启动时所属窗口、工作区和工作台。 |
| `NOMOO_WORKSPACE_ROOT` | 启动时手动关联的工作区根目录。未关联时不设置。 |
| `NOMOO_LAYOUT_PANE_ID` | 启动时所在的布局面板。 |
| `NOMOO_TAB_ID`、`NOMOO_SESSION_ID` | 此标签和本次终端会话。 |
| `NOMOO_PANE_ID` | 兼容旧版的 **Tab 裸 UUID**。需要布局面板时使用 `paneId`。 |
| `NOMOO_CLI_PATH` | 包内命令行工具可用时，指向其绝对路径。 |
| `NOMOO_SOCKET_PATH` | 随附 CLI 用来选择应用实例的内部连接信息。自动化直接调用 CLI。 |

假设终端从工作台 A 移到 B。`$NOMOO_DESK_ID` 仍指向 A，`nomoo here --field deskId` 返回 B。下面的查询适用于希望跟随移动的脚本。

```sh
nomoo --api 2 desk get self --field id
nomoo --api 2 pane get self --field id
nomoo --api 2 workspace get self --field rootDirectory
nomoo --api 2 workspace root self --explain
```

最后两行分别查询手动绑定值和包含自动推导的目录结果。详见[工作区目录](WORKSPACE-ROOT.md)。

移动或重命名保留 Tab 与现有会话的 ID。归档后请通过 `workspace history` 查找工作区。重新打开时，仍在内存的会话可能被复用。从磁盘恢复会重新分配 Tab ID，并在启动终端时创建新会话。恢复后重新查询目标。向正在运行的终端写入时，可用 `--if-session` 限定会话，用 `--if-foreground` 限定前台进程。

## 标题、状态与元数据

Workspace、Desk、Tab 均提供 `title`、可选 `status` 和 `metadata`。标题和状态可以重复，不能用来唯一定位对象。`--title` 最多 200 个字符，`--status` 最多 40 个字符，两者都拒绝控制字符。`--auto-title` 恢复自动标题，`--status ""` 清除状态。

```sh
nomoo --api 2 tab set self --meta task=build --meta branch=main
nomoo --api 2 tab get self --field metadata.task
nomoo --api 2 tab set self --unset-meta task --unset-meta branch
```

元数据是扁平的字符串键值表。每个对象最多 8 对，键和值合计最多 2048 个 UTF-8 字节。键以小写英文字母开头，后续允许小写字母、数字、下划线、点和连字符，总长最多 32 字符。值最多 256 个 UTF-8 字节，不能包含控制字符。同一命令不可重复写入同一个键，也不可同时写入和删除同一键。

`--field` 用点分隔层级。键本身包含点时，用 `--json` 读取完整对象再按原键取值。元数据可由同一用户的其他本地程序读取，请勿存放密钥。
