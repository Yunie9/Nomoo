# 版本说明

[English](README.md) · 简体中文 · [更新记录](../zh-CN/CHANGELOG.md) · [签名与分发](../zh-CN/RELEASING.md)

每个版本独占一个目录，目录名与 Git 标签完全一致，保留开头的 `v`。GitHub 发布页直接展示 `en.md` 正文，首行链接到简体中文版。

| 版本 | 简体中文 | English |
| --- | --- | --- |
| v0.1.1 | [标签移动与文件工具](v0.1.1/zh-CN.md) | [Tab moves and file tools](v0.1.1/en.md) |
| v0.1.0 | [首个正式版](v0.1.0/zh-CN.md) | [First stable release](v0.1.0/en.md) |
| v0.1.0-alpha.1 | [首个源码预览版](v0.1.0-alpha.1/zh-CN.md) | [First source preview](v0.1.0-alpha.1/en.md) |

首个正式版为 `v0.1.0`。在 `v1.0.0` 之前，补丁版本可以引入新功能。从 `v1.0.0` 起，补丁版本仅修复缺陷。发布脚本要求版本高于远端已有的最高有效版本标签。

## 准备版本

在完整克隆中同步标签，先用下一版版本号生成初稿。以下以修复版为例。

```sh
git fetch origin --tags
./scripts/release.sh 0.1.2 --draft-notes
```

命令根据上个可达的正式标签以来的非合并提交生成双语分类及提交链接，同步插入两份索引和更新记录入口。预发布版从上一个可达版本起算。提交标题仅在终端显示。将分类清单改写为面向用户的说明，补全安装、升级和变更记录，审阅后删除两份说明中的 `<!-- NOMOO-DRAFT -->`。命令不会覆盖已有版本目录、提交或推送。

1. 确认当前分支是 `main`，与 `origin/main` 指向同一提交，暂存区为空。配置 Git 推送权限和 `git tag -s` 所需的签名密钥，确认分支规则允许原子推送。
2. 审阅两份说明、索引和更新记录，保留这些修改，不要暂存。其他修改需提前单独提交。
3. 说明用户能做什么、如何安装或构建该版本，以及已知限制和升级注意事项。两种语言的信息应一致。英文稿使用指向该标签的 GitHub 绝对链接。
4. 英文稿以下面这行开头，两处版本号都要替换。中文稿用 `[English](en.md)` 链接回英文稿。

```md
[简体中文](https://github.com/Yunie9/Nomoo/blob/v0.1.2/docs/releases/v0.1.2/zh-CN.md)
```

## 在仓库根目录执行

```sh
./scripts/release.sh 0.1.2 --dry-run
./scripts/release.sh 0.1.2
```

第一条命令会访问 origin，检查双语说明、工作区、标签可用性并执行项目静态检查。预演不会签名、提交或推送。第二条命令更新应用版本号、递增构建号、仅提交发布相关文件、签署标签，最后将 main 和标签一起原子推送。

| 新标签 | 校验、测试和 Apple Silicon 构建通过后的行为 |
| --- | --- |
| `vX.Y.Z-alpha.N`、`-beta.N`、`-rc.N` | 自动公开预发布版 |
| `vX.Y.Z` | 创建草稿，人工审核后点击 **Publish release** |

正式版草稿默认附带 Ad-hoc 签名 ZIP，预发布版默认仅提供源码。保持 `NOMOO_RELEASE_BINARY` 未设置即可沿用这两项默认值。详见[签名与 Homebrew](../zh-CN/RELEASING.md)。通过仓库变量 `NOMOO_MACOS_RUNNER` 切换托管的 Apple Silicon 运行器，默认 `macos-15`，备选 `macos-26`。

## 失败恢复

- 签名或推送失败时，检查 `git status`、`git log -1` 和 `git tag -n`。复用本地发布提交，必要时补签标签，核对引用后重试 `git push --atomic origin HEAD:refs/heads/main refs/tags/<tag>`。若 main 强制要求 PR，走审核合并流程，再为合并后的 main 提交签署并推送新标签。
- 运行器不可用时，在 Actions 中重跑 **Release** 的失败任务。修改运行器设置后重新跑全部任务。不要移动公开标签，已打标签的内容有误时另发新版本。
- 源码预发布版因运行器不足而受阻时，在 **Actions → Release → Run workflow** 选择 `main` 并输入现有标签。工作流会核对标签所指提交在 main 上最近一次推送触发的 CI，包括源码测试、离线编辑器与许可证、Apple Silicon 构建和包校验。检查缺失或未通过时停止发布。正式版和二进制发布仍须走常规标签流程。
- 工作流会跳过已有发布和草稿。若草稿上传中断，人工检查并核对全部附件后再公开。发布后核对中文链接及源码提交。
