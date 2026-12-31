# 发布 Nomoo

[English](../RELEASING.md) · 简体中文 · [文档导航](INDEX.md)

[开发环境](DEVELOPMENT.md) · [打包指南](Packaging.md) · [更新记录](CHANGELOG.md) · [第三方声明](../../third-party/NOTICES.md)

请先阅读[版本说明与发布操作](../releases/README.zh-CN.md)。新版本标签触发[发布工作流](../../.github/workflows/release.yml)。正式版标签默认生成含 Ad-hoc 签名 ZIP 的草稿。预发布版默认自动发布源码。

## 首次配置仓库

- 将 `main` 设为默认分支。首次 CI 全部通过后，把 **Source and CLI** 和 **Apple Silicon build** 设为合并前的必需检查。保护 `v*` 标签，防止未经审查的创建、修改和删除。
- 启用[私密漏洞报告](https://docs.github.com/en/code-security/security-advisories/working-with-repository-security-advisories/configuring-private-vulnerability-reporting-for-a-repository)，核对[安全政策](SECURITY.md)。
- 创建名为 `release` 的 [GitHub 环境](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)。仅允许受保护的 `v*` 标签部署，在支持的情况下要求审核人批准。批准签名任务前，请核对标签实际指向的提交，包括打包脚本。签名材料请勿放在仓库级 Secrets 中。
- 保持仓库变量 `NOMOO_RELEASE_BINARY` 未设置以使用默认策略。显式设置 `true` 或 `false` 会对**所有**标签开启或关闭应用下载。默认的 `NOMOO_RELEASE_SIGNING=adhoc` 无需任何密钥。

### 可选的 Developer ID 签名

如需强制公证，将仓库变量设为 `NOMOO_RELEASE_SIGNING=developer-id`。失败时停止发布。在该环境中，将变量 `NOMOO_SIGN_IDENTITY` 设为 Developer ID Application 签名身份的完整名称，配置下表中的五个环境级 Secrets。切勿将导出的文件加入 Git。

| Secret | 内容 |
| --- | --- |
| `NOMOO_P12_BASE64` | 将 Developer ID Application 证书和私钥一同导出为 PKCS#12 后得到的 Base64 编码 |
| `NOMOO_P12_PASSWORD` | 导出密码 |
| `NOMOO_ASC_KEY_BASE64` | App Store Connect 团队 API 私钥文件的 Base64 编码 |
| `NOMOO_ASC_KEY_ID` | 密钥 ID |
| `NOMOO_ASC_ISSUER_ID` | 团队签发者 ID |

托管的 Mac 先编译引擎、应用和 CLI，之后工作流才将凭据传给[签名脚本](../../scripts/ci-release.sh)。脚本在签名和公证时明确指定临时钥匙串，退出时将其移除。公证失败时若 Apple 返回提交 ID，请保存脚本输出的 ID 以便查阅日志。[打包检查](../../scripts/finish-package.sh)会拒绝源码树有改动或构建清单不匹配的产物。仅最后发布的任务申请发布写入权限。开发构建无需签名凭据。

## 准备新版本

签名前，请确认发布团队持有应用标识 `dev.nomoo.app`。本地构建使用 `dev.nomoo.preview`，无法验证发行标识的归属。对照[随包声明](../../third-party/NOTICES.md)，逐项核对最终包中的字体、图标字形和商标署名。

1. 打标签前确认仓库变量。CI 从已核对的提交重新构建，不使用开发版引擎缓存。含应用包的预发布版校验后自动发布。
2. 核对 BuildInfo.txt 中的 `nomoo.signing`。仅 Developer ID 包要求公证票据和 Gatekeeper 评估。工作流会在签名前和发布前复核原始标签对象。仅从本次构建的暂存目录收集 ZIP，并将其摘要与签名任务的输出进行比对。包内外清单须一致且与标签对应的提交匹配。
3. 将发布中的三份产物下载至同一目录。在对应标签的源码目录中运行 `python3 -I scripts/verify-package.py /path/to/downloads/Nomoo-*.zip`。在全新账户中安装，测试启动、Finder、包内 CLI、通知、保留现有工作区的升级和回退。核对英文正文、中文链接及预发布标记，正式版草稿获批后手动发布。

本机构建见[打包指南](Packaging.md)。

## Homebrew

点击 **Publish release** 公开正式版后，[Distribute](../../.github/workflows/distribute.yml) 只处理标记为 Latest 的正式版。预发布版不更新 [Tap](https://github.com/Yunie9/homebrew-tap)。

1. 首次配置时，在 Nomoo 创建 `homebrew` 环境，仅允许 `main` 和受保护的正式版本标签部署。将只授权 `Yunie9/homebrew-tap`、具有 Contents 读写权限的细粒度令牌保存为该环境的 `NOMOO_TAP_TOKEN`。写入遵循 Tap 的分支规则。令牌可写整个 Tap 仓库，脚本只提交 `Casks/nomoo.rb`。
2. 只读的 macOS 任务从公开地址下载 ZIP、校验文件和构建清单，核对 GitHub 摘要，使用对应标签中的验包工具验证签名、资源、版本和提交，重新生成 Cask。首次验证安装，已有旧版时先安装旧版再升级。检查应用、CLI 链接和清单，最后卸载。签名任务已验证 CLI 版本。此测试保留隔离属性，首次打开仍需[人工验收](Packaging.md)。
3. 独立 Linux 任务核对 Cask 摘要，再次检查 Latest 和 ZIP 摘要，仅将验证过的版本推送到 Tap。内容相同则跳过，拒绝降级和同版本覆盖。缺少令牌、安装失败或推送受阻不会撤回已公开的 Release。

补发已有版本或修复配置后，选择 **Actions → Distribute → Run workflow**，选择 `main`，填写当前 Latest 标签，例如 `v0.1.0`。无需重建标签。仅源码的正式版无法分发 Cask。人工恢复可在对应标签下用三份正式附件运行 `python3 -I scripts/homebrew-cask.py /path/to/downloads > nomoo.rb`，审核后按 Tap 的规则提交。
