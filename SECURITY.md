# 安全问题报告

[English](#english)

如果发现订阅凭据泄露、未经用户操作就访问订阅、其他用户能读取账本等问题，请私下报告。**请勿在公开 Issue、PR 或讨论中披露漏洞细节。**

## 如何报告

1. 如果项目的 GitHub 仓库已启用私密漏洞报告，请在仓库的 **Security** 页面选择 **Report a vulnerability**。
2. 若没有此入口，请使用维护者在项目中公布的私密联系方式。若尚无可用渠道，可在公开 Issue 中仅询问「如何私下报告安全问题？」，等维护者确认渠道后再发送详情。

请说明受影响的 Surge Quota 版本和构建号、macOS 与 Surge Mac 版本、触发条件、预期行为、实际影响和最小复现步骤。若使用源码构建，请注明提交号。请标明已验证的版本，无需在真实账户上复现或测试其他版本。

**即使私下报告，也请使用虚构数据。** 请勿发送订阅链接、令牌、真实节点、配置文件、原始命令输出、账本或未脱敏的截图。如果已误发有效凭据，请尽快通过服务商撤销或更换，并移除公开内容。

普通使用问题、功能建议和不涉及泄露的计量偏差可提交脱敏后的 Issue。有关应用读取和保存的数据，请参阅[隐私说明](PRIVACY.md)。

## English

Report security or privacy issues privately. If the GitHub repository offers **Security → Report a vulnerability**, use that form. Otherwise use a private contact published by the maintainer. If none is available, open an issue asking only for a private reporting channel and wait for confirmation before sharing details.

Include the affected app version and build or commit, macOS and Surge Mac versions, impact and minimal steps using synthetic data. Never send real subscription URLs, tokens, proxy names, profiles, raw CLI output, ledger files or unredacted screenshots. If a credential was exposed, revoke or rotate it with the provider and remove the public content.

Use a sanitized public issue for ordinary bugs and feature requests. See [Privacy](PRIVACY.md#english) for data handling details.
