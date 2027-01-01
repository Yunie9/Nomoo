# Nomoo CLI 命令参考

[English](../CLI.md) · 简体中文

[文档导航](INDEX.md) · [ID 与调用上下文](CLI-CORE.md) · [分屏与布局](CLI-LAYOUT.md) · [终端操作](CLI-TERMINAL.md) · [通知与状态](NOTIFICATIONS.md) · [快捷键](KEYBINDINGS.md)

在 Nomoo 里打开一个终端即可使用 `nomoo`。如果 Shell 启动文件重置了 `PATH`，可以运行 `"$NOMOO_CLI_PATH" help`。从外部应用调用时，使用 `Nomoo.app/Contents/Helpers/nomoo`。控制窗口和会话需要先启动 Nomoo。

**双版本并行运行。** 随包的 `nomoo` 默认连接所属应用，拒绝继承另一版本的连接。单独用 SwiftPM 构建的 CLI 默认连接 Nomoo Dev。使用 `"$NOMOO_CLI_PATH"` 可访问当前终端所属的实例。

**Nomoo Dev** 的侧栏顶部显示 `DEV`。开发版额外提供 `nomoo-dev` 命令，在开发版内保留当前标签页上下文。从正式版终端调用时，它会丢弃正式版连接和标签页 ID，连接开发版主实例。此时请显式指定开发版目标 ID，不能沿用正式版的 `self`。请先启动开发版。

在项目根目录可通过下面的固定路径调用。如果希望在其他终端直接输入 `nomoo-dev`，可选用第二条命令，在 PATH 中已有的目录建立链接。示例假设 `~/.local/bin` 已存在，不覆盖同名文件。

```sh
.build/releases/Nomoo-latest-dev/Nomoo.app/Contents/Helpers/nomoo-dev capabilities --json
ln -s "$PWD/.build/releases/Nomoo-latest-dev/Nomoo.app/Contents/Helpers/nomoo-dev" "$HOME/.local/bin/nomoo-dev"
```

以下示例使用 `--api 2`，该选项放在命令名之前。脚本建议始终写明版本，尤其是 `workspace list`、`desk new` 和 `file open` 等[保留旧行为的命令](#兼容旧脚本)。

```sh
nomoo --api 2 here --json
nomoo --api 2 tree
nomoo --api 2 tab list --desk self --json
```

第一条显示发起命令的标签及其归属，第二条列出打开的窗口和工作区，第三条列出调用者所在工作台的全部标签，包括侧栏收起的普通标签。

**本机访问范围。** 默认情况下，同一 macOS 用户运行的本地程序可以通过 CLI 读取终端输出、输入内容和启动命令。可在「设置 → 通用 → 隐私」关闭「允许 CLI 访问终端」。该开关只控制 `terminal` 命令族。ID 用于定位，不提供授权。避免将终端输出、路径和元数据写入公开日志。详见[本机隐私](USAGE.md#本机隐私)。

## 直接打开路径

传入一个已存在的本地路径即可在前台打开。相对路径从 Shell 当前目录解析。目录会优先切换到调用窗口内已绑定该目录的工作区，找不到时新建。文件在调用终端所在的工作台打开，已打开时复用原标签。从外部终端调用时使用当前 Nomoo 窗口。请先启动应用。

```sh
nomoo .
nomoo ~/Projects/nomoo
nomoo README.md
nomoo Sources/main.swift:100
```

行号从 1 开始。如果存在名为 `notes.txt:12` 的文件，优先打开该文件。命令名优先于同名文件，遇到命令或选项重名时可写成 `./tree` 或 `./-notes`。简写成功时不输出内容，脚本建议使用下方的显式命令。

## 帮助与命令发现

| 命令 | 用途 |
|---|---|
| `nomoo --version` | 查看包内 CLI 对应的应用版本。 |
| `nomoo help`、`nomoo help tab move --json` | 查看本地帮助或指定子命令的用法。 |
| `nomoo schema --json` | 离线查看此版本 CLI 的命令、对象类型及退出码。 |
| `nomoo capabilities --json` | 查询当前运行实例的 `instanceId`、`apiVersions` 和 `actions`。判断能否访问终端时用这一项。 |
| `nomoo completion zsh` | 输出补全脚本。也支持 `bash`、`fish`，不改动 Shell 配置。 |

自动化通过 CLI 发起，内部连接协议不属于公开接口。需要了解状态时按需查询，等待某个终端变化时用 `terminal wait`。

## 查找和切换

下表及后续命令表省略 `nomoo --api 2` 前缀。`TYPE` 可以是 `window`、`workspace`、`desk`、`pane`、`tab`、`split` 或 `session`。方括号表示可选参数。

| 命令 | 范围和结果 |
|---|---|
| `here` | 调用终端的 Tab 与当前父级。 |
| `tree` | 文本显示逻辑层次，JSON 返回包含分屏节点和会话的有序对象数组。 |
| `list` | 默认列出调用者所在工作区的 Tab。显式过滤时按指定范围列出 Tab。 |
| `TYPE list` | 默认列出实例内所有已打开窗口中的该类对象。 |
| `get ID`、`TYPE get ID` | 查询一个对象。手动查询可以使用唯一短名。 |
| `TYPE current` | 查询调用终端对应的该类对象。Split 没有 `current`。 |
| `focus ID`、`TYPE focus ID` | 切换到指定对象，支持唯一短名。Split 不能接收焦点。 |
| `workspace next [ID]`、`desk prev [ID]` 等 | Workspace 在窗口内循环，Desk 在工作区内循环，Pane 和 Tab 在工作台内循环。四类均支持 `next` 和 `prev`，默认以调用者为起点。 |
| `window new`、`window sidebar [ID]`、`window fullscreen [ID]` | 新建窗口、切换侧栏或切换全屏。 |

`tree` 和列表支持 `--window`、`--workspace`、`--desk`、`--pane`、`--tab`。多个条件必须属于同一条归属路径，冲突返回 `CONFLICT`。

通过 `self` 定位调用者，通过 `focused` 查询当前键盘焦点。在 Nomoo 之外运行时，可先用 `tree --json` 获取完整 ID。脚本示例中以 `$tab` 等变量表示已获取的完整 ID。移动标签后的环境变量和对象字段见 [ID 与调用上下文](CLI-CORE.md)。

## 创建和修改

`new` 在后台创建内容，不切换正在输入的标签。创建工作区和工作台时会一并创建首个终端。结果包含 `workspace`、`desk`、`tab` 三个对象。要直接取得新标签 ID，使用 `--field tab.id`。

| 命令 | 定位与目录 |
|---|---|
| `workspace new [--window ID] [--root DIR]` | 在目标窗口创建工作区。可选关联一个根目录。 |
| `desk new [--workspace ID]` | 在目标工作区创建工作台。Desk 不绑定目录。 |
| `tab new` | 向目标面板追加终端。`--tab ID`、`--pane ID`、`--desk ID` 任选一个，指定 Desk 时使用它记住的焦点区域。 |

三种创建命令都支持 `--title TEXT`、`--cwd DIR`，目标默认为 `self`。显式 `--cwd` 只指定初始工作目录。省略时，创建工作区或 Desk 优先使用目标工作区可用的关联根目录，否则使用 CLI 当前目录。新建单个 Tab 默认使用 CLI 当前目录。

```sh
nomoo --api 2 workspace set self --title "Release"
nomoo --api 2 desk set self --auto-title
nomoo --api 2 tab set self --status running --meta task=build
nomoo --api 2 tab set self --status "" --unset-meta task
```

`workspace set`、`desk set` 和 `tab set` 都接受 `self` 或完整 ID。`--auto-title` 与 `--title` 互斥。空状态会清除现有状态。`--meta KEY=VALUE` 和 `--unset-meta KEY` 可重复，每个对象最多 8 对字符串。详见[字段限制](CLI-CORE.md#标题状态与元数据)。

只有工作区支持 `--root DIR` 和 `--clear-root`。`workspace get self --field rootDirectory` 查询手动关联值，`workspace root [ID] --explain` 显示[目录选择依据](WORKSPACE-ROOT.md)。修改根目录不改变已运行进程的工作目录。

## 分屏与打开文件

下面的示例从本仓库根目录运行。第一步在后台创建工作台并取得其中的终端 ID，第二步在这个工作台的右侧打开文件，最后一步才切换焦点。

```sh
(
  set -e
  anchor=$(nomoo --api 2 desk new --title Review --field tab.id)
  file=$(nomoo --api 2 file open 'demo/report.py#L8' --tab "$anchor" --placement right --field tab.id)
  nomoo --api 2 focus "$file"
)
```

`file open PATH [--tab ID] [--placement right]` 以 CLI 当前目录解析相对路径，可附行号。目标必须位于**当前未展示的 Desk**。同一 Desk 内已打开的文件会复用原标签。目标 Desk 正在展示时返回 `CONFLICT`，需要直接在前台打开时可在调用终端执行 `nomoo file open demo/report.py --line 8`，这里有意使用旧版入口。

| 操作 | 命令 |
|---|---|
| 新建或调整分屏 | `pane split`、`pane resize`、`pane swap`、`pane merge` |
| 移动已有标签或让它独占新分屏 | `tab move`、`tab split` |
| 保存、检查和导入布局 | `layout export`、`layout check`、`layout apply` |

方向、比例、跨 Desk 移动和模板格式见[分屏与布局](CLI-LAYOUT.md)。模板包含本地路径，分享前请检查。

## 终端、通知与快捷键

| 命令族 | 可执行的操作 |
|---|---|
| `terminal` | `read`、`screen`、`capture`、`selection` 查询内容，`status`、`size`、`cwd`、`process` 查看运行状态。 |
| `terminal` | `type`、`paste`、`key`、`submit`、`interrupt`、`eof` 输入或发送按键，`wait` 有限等待，`spawn` 在新终端启动进程。 |
| `notify` | `--kind waiting`、`done` 或 `failed`，必须提供 `--title`。支持 `--body`、`--tab`、`--silent`、`--request-id`。 |
| `notification` | `list`、`unread`、`get` 查询，`read` 标为已读，`focus` 跳转，`clear` 清理。 |
| `keybinding` | `list`、`get`、`check`、`set`、`reset`，支持 `app`、`activity`、`editor` 三个作用域。 |
| `action list`、`action run ACTION [--tab ID]` | 列出菜单动作、快捷键和可用性，或执行前台动作。目标必须是当前活动窗口选中的标签。 |

读取和写入终端前先确认目标。多行粘贴可能立即执行命令。会话约束、前台进程检查及等待条件见[终端操作](CLI-TERMINAL.md)。键位修改和冲突检查见[快捷键](KEYBINDINGS.md)。

**状态和通知相互独立。** 设置状态不会发送通知，阅读通知不会改变状态。`--silent` 仅发送站内通知，`accepted` 表示 Nomoo 已受理。系统是否显示横幅还取决于系统设置和权限。详见[通知与状态](NOTIFICATIONS.md)。

## 自动化操作示例

### 任务结束后提醒

把 `make test` 换成项目的测试命令。下面的子 Shell 保留测试命令的退出码，即使通知发送失败也不改变测试结果。

```sh
(
  rc=0
  make test || rc=$?
  result=done
  if [ "$rc" -ne 0 ]; then result=failed; fi
  nomoo --api 2 notify --kind "$result" --title "Tests ($rc)" || :
  exit "$rc"
)
```

### 按顺序创建工作台和标签

`batch [FILE|-] [--continue-on-error]` 接受 JSON 数组。不指定文件或传 `-` 时读取标准输入。下面的例子创建一个工作台，再向它追加 Build 标签并发送站内提醒。

```sh
nomoo --api 2 batch --json <<'JSON'
[
  {"id":"dev","action":"desk.new","params":{"workspace":"self","title":"Dev"}},
  {"id":"build","action":"tab.new","params":{"desk":{"$ref":"dev.desk.id"},"title":"Build"}},
  {"id":"state","action":"tab.set","params":{"id":{"$ref":"build.tab.id"},"status":"waiting"}},
  {"id":"review","action":"notify","params":{"tab":{"$ref":"build.tab.id"},"kind":"waiting","title":"请检查构建","silent":true}}
]
JSON
```

- 每批 1–32 步，输入最多 128 KiB。每步 `id` 唯一，以英文字母开头，后续允许字母、数字、下划线和连字符，总长最多 40 个字符。
- `action` 支持 `workspace`、`desk`、`tab` 的 `new`、`get`、`set`、`focus`，以及 `file.open`、`notify`。参数名去掉 `--`。目标对象使用 `params.id`，通知请求标识写作 `requestId`。
- `new` 支持父级、`title` 和 `cwd`，`set` 支持 `title` 和 `status`，工作区还可用 `root`。`file.open` 接受 `path` 和可选 `tab`。`notify` 接受 `kind`、`title`、`body`、`tab`、`requestId` 和 `silent`。
- `silent` 为布尔值。其余值是字符串或指向前序步骤结果中字符串字段的 `$ref`。先检查整批参数结构和引用顺序，执行每步时再校验解析后的参数。
- 默认失败即停。加 `--continue-on-error` 可继续执行独立步骤。报告中的 `state` 为 `completed`、`failed` 或 `skipped`。任一步失败整批返回非零，已完成的操作不会回滚。

## 归档与关闭

`workspace close [ID] [--dry-run]` 归档工作区。原窗口仍保留运行会话时可以接回。从磁盘恢复会启动新的 Shell。`workspace history` 返回历史项，其中 `inMemory` 表示原窗口仍持有工作区，`running` 表示至少有一个存活的终端会话。

归档期间，对目标工作区执行终端命令或更改同一窗口的布局可能返回 `BUSY`。Nomoo 在后台写入归档布局，完成后再自动保存其他窗口的修改。请等归档命令返回后再关闭、删除或重新打开其他工作区。其他工作区的已有终端仍可读取输出、发送输入。提交布局前，Nomoo 会检查客户端连接和请求时限。如果在检查之后才超时，归档仍可能成功。

```sh
nomoo --api 2 workspace history --json
nomoo --api 2 workspace reopen "$workspace" --focus --json
```

`$workspace` 必须取自历史项的完整 ID。省略 `--focus` 默认后台恢复，返回值 `reusedSessions` 表示是否复用会话。只读存储仍可查询历史，归档、重开和删除会返回 `BUSY`。归档或恢复后未收到回复时，先核对活动列表和历史，避免重复执行。

**以下操作会结束会话或永久删除历史。** `tab close`、`pane close`、`desk close` 关闭对应内容。最后一个标签关闭后空工作台也会删除，工作区清空后会一并移除，不进入归档。`workspace delete ID` 仅接受已归档工作区的完整 ID。

重开和删除工作区时，Nomoo 在后台写入布局。请等待重开命令返回或删除操作结束，再执行下一次归档操作。停止已归档工作区的任务前，Nomoo 会检查活动布局和归档文件能否写入。如果任务停止后才发生写入故障，归档可能仍然保留，已停止的任务需要手动重启。

先用完整目标 ID 预览。核对 `tabIds`、`sessionIds`、`foreground`、`dirtyTabIds`、`removesDesk` 和 `removesWorkspace`，保存未提交的编辑。

```sh
nomoo --api 2 tab close "$tab" --dry-run --json
```

确认后使用**同一次预览**返回的 `revision`。将下例中的 `$revision` 设为该值。请从另一个 Tab 操作，以免关闭发起命令的终端。

```sh
nomoo --api 2 tab close "$tab" --yes --if-revision "$revision" --json
```

预览一次有效，最长 60 秒，应用只保留最近 64 份。确认不足返回 `CONFIRMATION_REQUIRED`。预览失效、目标或任务变化、仍有未保存文件时返回 `CONFLICT`，需重新检查预览。

确认响应里有 `operationId` 和 `state`。将 `$operation` 设为该 ID，按需查询 `nomoo --api 2 operation get "$operation" --json`。应用最多保留 128 项，退出时清空。命令返回成功只说明请求已受理，**仅 `completed` 表示操作完成**。

| `state` | 含义 |
|---|---|
| `pending` | 正在处理，稍后查询。 |
| `completed` | 已关闭或删除并保存。 |
| `blocked` | 编辑器或任务阻止关闭。不会自动强杀。 |
| `conflict` | 内容、任务或目标已变化。 |
| `failed` | 操作失败，检查 `message`。即使标签保留，已经退出的程序也不会自动恢复。 |

## 脚本输出与退出码

支持结构化输出的命令可选择以下一种模式。单值参数不得重复。`--meta` 和 `--unset-meta` 可以针对不同键多次使用。

| 选项 | 行为 |
|---|---|
| `--json` | 标准输出为 JSON。成功包含 `api`、`requestId`、`ok` 和 `data`。失败包含 `ok: false` 和 `error`，批处理还会附上逐步结果。 |
| `--field PATH` | 从 `data` 开始逐级读取，如 `desk.id`、`0.title`。数组索引从 0 开始。 |
| `--quiet` | 不输出常规结果，仍应检查退出码。 |

`--field` 的空路径会在执行前被拒绝。路径语法合法但结果中不存在该字段时，命令可能已经完成，取值仍会失败。对新建、写入、通知等操作，请先查询目标再决定是否重试。

| 退出码 | `error.code` |
|---|---|
| 0 | 成功 |
| 1 | 未归类错误 |
| 3 | `NO_CONTEXT`、`TARGET_GONE`、`NO_UNREAD` |
| 4 | `UNSUPPORTED` |
| 5 | `DENIED` |
| 6 | `CONFIRMATION_REQUIRED` |
| 7 | `AMBIGUOUS`、`BUSY`、`CONFLICT` |
| 8 | `TIMEOUT` |
| 9 | `UNREACHABLE` |
| 10 | `TOO_LARGE` |
| 64 | `INVALID_ARGUMENT` |

单个编码请求最多 16 KiB，响应最多 256 KiB。超时或断开后，已开始的操作仍可能完成。只有部分只读请求遇到通信错误时返回 `error.retryable: true`。`requestId` 用于标识本次输出。需要重试保护时，请按通知或终端命令的说明使用 `--request-id`。

## 兼容旧脚本

未写 `--api 2` 时，部分同名命令沿用旧的参数、输出和焦点行为。下表中的命令只省略 `nomoo`。旧版 `--target` 一般指向内容 Tab，可从调用终端继承。

| 旧用法 | 行为 |
|---|---|
| `workspace list --json` | 直接输出工作区数组。顶层 `paneID` 是焦点 Tab，`tabs[].paneID` 才是布局面板。 |
| `workspace new --name NAME [--cwd DIR]` | 返回新工作区 UUID。 |
| `desk list`、`desk new [--target TAB]`、`desk focus UUID` | 列出、创建或切换工作台。旧别名 `group`、`layout new` 仍供既有脚本使用。 |
| `tab new [--target TAB]`、`pane split --target TAB --right` | 创建并返回 Tab UUID。分屏也可用 `--down`。 |
| `tab move --target TAB --beside TAB [--down]` | 将标签移到目标旁边。可改用 `--merge` 合并进目标面板。 |
| `set --target UUID` | 用 `--title` 或 `--status` 修改工作区、工作台或标签。 |
| `notify --status done --title TEXT` | 旧状态只支持 `done`、`failed`。 |
| `file open PATH [--line N] [--target TAB]` | 前台打开或复用文件。行号从 1 开始。 |
