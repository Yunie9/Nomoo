# 分屏、移动与布局模板

[English](../CLI-LAYOUT.md) · 简体中文 · [文档导航](INDEX.md)

以下命令在 Nomoo 终端内运行。脚本应使用返回的完整 ID。外部进程用明确的 `--pane`、`--desk` 或 `--workspace` 指定目标。

## 调整布局

```sh
# 在调用者左侧新建一个占原面积 40% 的终端
new=$(nomoo pane split --direction left --ratio 0.4 --title Build --field id)
side=$(nomoo tab get "$new" --field paneId)

nomoo pane resize "$side" --ratio 0.3
nomoo pane swap "$side" --with self
nomoo pane merge "$side" --with self

# 将既有标签移去下方，再并回原分屏
nomoo tab split "$new" --pane self --direction down
nomoo tab move "$new" --pane self
```

- `pane split [PANE | --pane ID | --tab ID]` 默认向右。支持 `left`、`right`、`up`、`down`，可用 `--cwd DIR` 指定启动目录。结果是新建的 Tab。
- `pane resize PANE --ratio N` 调整该 Pane 在直属分屏中的比例。分屏时比例指新区域，取值 0.1–0.9，默认 0.5。空间不足返回冲突。
- `pane swap A --with B` 在同一 Desk 内交换两个 Pane。`pane merge A --with B` 将 A 的所有 Tab 追加到 B 并移除 A。返回保留的 Pane。
- `tab move TAB --desk DESK` 将 Tab 追加到同一工作区内目标 Desk 记住的分屏。也可用 `--pane PANE` 直接指定分屏。Tab 与 Shell 会话 ID 保持不变。原 Desk 为空时自动移除。
- 布局命令保留正在输入的 Tab。会将它移到后台的操作返回冲突。先显式切换到另一个标签再移动。需要前台聚焦时调用 `nomoo focus ID`。
- 旧脚本的 `pane split --target TAB --right`、`tab move --target TAB --beside TAB` 和 `layout new` 保留原有行为。

分屏返回 `CONFLICT` 时，先查看错误说明。当前工作台有弹窗或输入法正在组字时，先完成操作。空间不足时可放大窗口或调整比例。如果终端启动失败，请单独排查启动问题。脚本应依据错误码判断，提示文字可能调整。

## 复用一个 Desk

```sh
nomoo layout export > desk.json
nomoo layout check desk.json
desk=$(nomoo layout apply desk.json --field id)
nomoo focus "$desk"
```

`layout export [--desk ID]` 默认把模板原文写到标准输出。使用 `--json` 时模板在响应的 `data` 中。模板含绝对路径，分享前检查个人目录和文件名。`layout check` 在当前实例中检查结构、目录和文件，返回分屏数和标签数。`layout apply FILE [--workspace ID]` 执行同样的检查并后台添加全新 Desk，首次使用时才创建终端、文件和工具视图。原有布局不受影响。导入时可用 `-` 读取标准输入，指定 `--cwd` 覆盖相对路径的基准目录。默认基准是模板文件所在目录，读标准输入时为调用者目录。

```json
{
  "version": 1,
  "title": "Review",
  "focus": 0,
  "split": "horizontal",
  "ratio": 0.6,
  "children": [
    {"tabs": [{"type": "terminal", "title": "Build", "cwd": "."}]},
    {"tabs": [{"type": "file", "path": "README.md"}], "selected": 0}
  ]
}
```

工具标签可使用 `{"type":"files","cwd":"."}` 或 `{"type":"activity"}`。两者都接受可选的 `title`、`cwd`，不会启动 Shell。导出文件工具标签时，`cwd` 记录当前浏览目录。模板不包含查询、筛选条件或通知。含工具标签的模板需要 Nomoo 0.1.1 或更高版本。

`horizontal` 是左右分屏，`vertical` 是上下分屏，`ratio` 表示第一个子区域占比。`focus` 按从左到右、从上到下的顺序索引 Pane，`selected` 索引 Pane 中的 Tab。两者从零开始。导入创建全新 ID，忽略运行现场，不带入历史、状态、草稿或凭据。模板仅允许列出的字段，含命令、环境或其他未知字段时拒绝导入。最多 64 个标签和 12 层分屏，编码后的请求受 16 KiB 上限约束。
