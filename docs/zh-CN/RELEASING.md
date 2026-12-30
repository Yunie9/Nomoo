# 发布 Nomoo

[English](../RELEASING.md) · 简体中文 · [文档导航](INDEX.md)

[开发环境](DEVELOPMENT.md) · [打包指南](Packaging.md) · [更新记录](CHANGELOG.md) · [第三方声明](../../third-party/NOTICES.md)

向 `main` 推送提交或推送版本标签会触发开发版 CI。创建带签名的下载包需要单独手动运行[发布工作流](../../.github/workflows/release.yml)。工作流在 GitHub 上创建发布草稿后即停止。

## 首次配置仓库

- 将 `main` 设为默认分支。首次 CI 全部通过后，把 **Source and CLI** 和 **Apple Silicon build** 设为合并前的必需检查。保护 `v*` 标签，防止未经审查的创建、修改和删除。
- 启用[私密漏洞报告](https://docs.github.com/en/code-security/security-advisories/working-with-repository-security-advisories/configuring-private-vulnerability-reporting-for-a-repository)，核对[安全政策](SECURITY.md)。
- 创建名为 `release` 的 [GitHub 环境](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments)。仅允许从 `main` 部署，在支持的情况下要求审核人批准。批准签名任务前，请核对标签实际指向的提交，包括打包脚本。签名材料请勿放在仓库级 Secrets 中。
- 在该环境中，将变量 `NOMOO_SIGN_IDENTITY` 设为 Developer ID Application 签名身份的完整名称，配置下表中的五个环境级 Secrets。切勿将导出的文件加入 Git。

| Secret | 内容 |
| --- | --- |
| `NOMOO_P12_BASE64` | 将 Developer ID Application 证书和私钥一同导出为 PKCS#12 后得到的 Base64 编码 |
| `NOMOO_P12_PASSWORD` | 导出密码 |
| `NOMOO_ASC_KEY_BASE64` | App Store Connect 团队 API 私钥文件的 Base64 编码 |
| `NOMOO_ASC_KEY_ID` | 密钥 ID |
| `NOMOO_ASC_ISSUER_ID` | 团队签发者 ID |

托管的 Mac 先编译引擎、应用和 CLI，之后工作流才将凭据传给[签名脚本](../../scripts/ci-release.sh)。脚本在签名和公证时明确指定临时钥匙串，退出时将其移除。公证失败时若 Apple 返回提交 ID，请保存脚本输出的 ID 以便查阅日志。[打包检查](../../scripts/finish-package.sh)会拒绝源码树有改动或构建清单不匹配的产物。仅最后创建草稿的任务申请发布写入权限。开发构建无需签名凭据。

## 准备新版本

签名前，请确认发布团队持有应用标识 `dev.nomoo.app`。本地构建使用 `dev.nomoo.preview`，无法验证发行标识的归属。对照[随包声明](../../third-party/NOTICES.md)，逐项核对最终包中的字体、图标字形和商标署名。

1. 更新 [Info.plist](../../Sources/Info.plist) 中的 `CFBundleShortVersionString`，递增 `CFBundleVersion`。补充[更新记录](CHANGELOG.md)，核对[第三方声明](../../third-party/NOTICES.md)，并在受支持的 Mac 上用全新检出的代码测试。
2. 将审查通过的改动合并至 `main`。按照仓库签名策略为该提交打标签，例如 `v0.1.0-alpha.1`、`v0.1.0-beta.1`、`v0.1.0-rc.1` 或 `v0.1.0`。数字部分须与应用版本一致，后缀用于标识 GitHub 预发布版本。每个分发包都应使用不同的构建号。
3. 推送标签并检查对应的 CI 结果。在 **Actions → Draft macOS release** 中选择 `main`，输入已有标签并运行工作流。校验步骤确认该标签指向 `main` 历史中的提交。签名任务检出该提交，跳过 CI 框架缓存，重新构建锁定版本的引擎。
4. 核对 Apple 的[公证](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution/)结果、附加到应用的公证票据、Gatekeeper 评估和解压后的应用。工作流会在签名前和创建草稿前复核原始标签对象。仅从本次构建的暂存目录收集 ZIP，并将其摘要与签名任务的输出进行比对。包内外清单须一致且与标签对应的提交匹配。
5. 将草稿中的三份产物下载至同一目录。在对应标签的源码目录中运行 `python3 -I scripts/verify-package.py /path/to/downloads/Nomoo-*.zip`。在全新账户中安装，测试启动、Finder、包内 CLI、通知、保留现有工作区的升级和回退。核对自动生成的发布说明及预发布标记，获批后手动发布。

本地发布时，按[打包指南](Packaging.md)配置 `NOMOO_SIGN_IDENTITY` 和 `NOMOO_NOTARY_PROFILE`。先运行 `sh scripts/package.sh --check-release`，该预检只在本机运行，不会连接 Apple。运行 `sh scripts/package.sh --release` 会将已签名的应用提交给 Apple，并生成本地发布产物。开发版启动入口保持不变。
