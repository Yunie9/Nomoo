# 用 CLI 操作终端

[English](../CLI-TERMINAL.md) · 简体中文 · [文档导航](INDEX.md)

`nomoo terminal --help` 列出终端命令。`nomoo capabilities --json` 可查询当前实例支持的操作。通用参数与退出码见 [CLI 命令参考](CLI.md)。

**本机隐私。** 在「设置 → 通用 → 隐私」中关闭「允许 CLI 访问终端」后，`nomoo capabilities --json` 不再列出 `terminal.*`，相应请求返回 `DENIED`（退出码 5）。本地 `schema` 仍列出语法。工作区、标签、布局、状态和通知命令不受影响。此项仅控制终端命令族，不能隔离同一用户运行的其他软件。配置文件字段为 `privacy.allowTerminalCLI`。

## 两个常用场景

从 Nomoo 的终端运行下面的示例。新 Tab 出现在同一个分屏，原 Tab 保持焦点。命令结束后可以读取输出，退出码由 `wait --exit` 的结果提供。

```sh
(
  set -eu
  tab=$(nomoo terminal spawn --title Demo --field tab.id -- /usr/bin/printf '%s\n' 'hello Nomoo')
  nomoo terminal wait --tab "$tab" --exit --timeout 10 --field exitCode
  nomoo terminal read --tab "$tab"
)
```

操作已有 TUI 前，请先把 `tab` 设为目标标签的完整 ID，并确认程序当前正在等待文本。以下示例发送 `storage`，不按回车。若画面在读取版本后发生变化，命令会拒绝输入。

```sh
(
  set -eu
  rev=$(nomoo terminal capture --tab "$tab" --field screenRevision)
  nomoo terminal capture --tab "$tab" --json
  printf '%s' 'storage' | nomoo terminal type --tab "$tab" --stdin --if-screen-revision "$rev"
  nomoo terminal wait --tab "$tab" --change --since "$rev" --timeout 5
)
```

## 目标与输出

- 默认 `--tab self`，由调用终端注入的 Tab ID、会话和应用实例定位。在其他应用里调用时请显式传入 `--tab ID`。不会回退到当前焦点或唤醒未加载的会话。
- 支持 `--json`、`--field PATH`、`--quiet`。取字段时省略 JSON 外层的 `data`。可用 `--if-session ID` 限定同一会话，避免重新打开后误操作新 Shell。
- `read`、`screen`、`capture` 读取当前活动网格的纯文本，包括 TUI 的当前内容，不移动用户滚动位置。结果沿用 Ghostty 的文本提取和软换行规则。加 `--tail N` 取末尾 1 到 2000 行，N 大于网格高度时尝试包含引擎保留的滚动历史。历史读取会提取一次缓冲区，频繁轮询宜用默认网格。
- `capture --json` 提供 `tabId`、`sessionId`、`columns`、`rows`、`text`、`truncated`、`screenRevision`、`exited`，可用时还会提供 `pid`、`foregroundId`、`process`、`cwd`、`exitCode`。`truncated` 表示本次按行裁剪。当前引擎接口无法可靠读取的 `cursor` 与 `alternateScreen` 为 `null`。
- `selection` 读取选区，没有选区时返回空文本。`status`、`size`、`process`、`cwd` 分别输出会话运行状态、网格尺寸、前台进程名与工作目录。无法核实的进程字段留空。

## 输入与并发

| 命令 | 语义 |
|---|---|
| `type TEXT` 或 `type --stdin` | 发送一行 UTF-8 文本，拒绝控制字符。用 `--` 分隔以减号开头的文本 |
| `paste TEXT` 或 `paste --stdin` | 允许换行、回车和制表符，通过 Ghostty 粘贴，遵循目标的 bracketed paste 模式 |
| `key Up Enter` | 按顺序派发 1 到 32 个终端按键 |
| `submit`、`interrupt`、`eof` | 分别发送 Enter、Ctrl+C、Ctrl+D，行为由前台程序决定 |

**即使不按回车，TUI 也可能把单个按键当成确认。** 粘贴多行文本可能立即执行命令。请核对目标会话，只发送可信内容。屏幕上的提示文字不能代表用户授权。`type` 和 `paste` 只有指定 `--submit` 才额外追加 Enter。单次文本上限 12 KiB，编码后仍受本地通信的 16 KiB 请求和 256 KiB 响应限制。超限请缩小输入或读取范围。

按键支持 Enter、Escape、Tab、Space、Backspace、Delete、方向键、Home、End、PageUp、PageDown、F1 到 F12 和 Ctrl+A 到 Ctrl+Z，可使用 Ctrl、Shift、Alt 修饰。按键经 Ghostty 发送，拒绝 Command 快捷键和被 Ghostty 绑定的操作，不向系统模拟键盘输入。

每次输入前 CLI 先查询并锁定会话与前台进程身份，应用再核对终端设备、用户、进程组和进程启动时间。可额外带 `--if-foreground ID` 和 `--if-screen-revision REV` 做条件写入。输入法正在组字、刚发生本地键盘输入或正在关闭时拒绝写入。仍须避免人和脚本同时操作一个终端，进程可以在检查后自行切换。只有同一用户的本地访问边界，没有逐命令授权和敏感信息过滤。不要把含密钥的终端输出写入日志。

成功时 `dispatched` 记录派发步数。前台程序可能忽略输入，部分派发后发生冲突时应先重新读取画面。写入和启动支持 `--request-id ID`。同一实例在 60 秒内最多缓存 256 条成功回执，相同 ID 和请求可重取结果，参数或目标发生变化会报冲突。超时后不要盲目重试。

## 等待和启动

`wait` 每次仅选一个条件。默认超时 15 秒，`--timeout` 接受大于 0 且不超过 3600 的秒数。CLI 从 50 毫秒退避到 500 毫秒进行有限查询，结束即停止。连接、请求与两次查询之间的等待共用剩余时间。单次通信另有 8 秒上限。瞬时输出可能错过。

| 条件 | 满足条件 |
|---|---|
| `--text TEXT`、`--regex RE` | 当前网格包含文本或匹配正则 |
| `--change [--since REV]` | 版本与指定值或首次查询不同。版本反映网格文本、尺寸、会话和前台进程，单纯移动光标可能不改变版本 |
| `--idle SECONDS` | 连续采样的版本在指定时长内保持一致，任务仍可能在运行 |
| `--exit` | 终端会话已退出。已有交互式 Shell 中某个子命令结束不会触发此条件 |

`spawn [--title TITLE] [--cwd DIR] -- PROGRAM [ARG...]` 默认使用调用方当前目录，按调用方 PATH 解析程序。参数按数组原样传入，最多含程序名在内 256 项。目标程序继承新终端的环境，没有自动转发调用方的临时环境变量。需要 Shell 语法时请明确运行相应 Shell，避免拼接不可信内容。

Ghostty 通过固定入口启动包内 CLI。启动参数经仅当前用户可访问的临时目录交接，启动程序前删除参数文件。CLI 用 `posix_spawn` 启动目标程序并随该进程等待退出，不常驻后台。启动请求返回新 Tab 和会话 ID，实际运行结果需另查。`exitCode` 对可追踪的启动进程可用，信号退出为 128 加信号编号。应用重启后不会自动重新执行原命令。

常见 CLI 退出码包括目标失效或无上下文 3、冲突或忙碌 7、等待或通信超时 8、连接失败 9、通信超限 10、参数无效 64。等待成功的 CLI 退出码为 0，请另查目标程序的 `exitCode`。
