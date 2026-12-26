# 隐私说明

[English](#english)

Surge Quota 在你的 Mac 上估算套餐用量。无需账号，没有项目后端、广告、遥测或第三方分析。**手动添加、从 Surge 扫描当前配置和日常计量都不需要向服务商发起请求。**

## 读取哪些数据

应用通过本机 `surge-cli` 读取策略组、节点和分节点流量统计。累计上传和下载字节用于计量，实时速率用于调整刷新频率。导入时还会按需读取当前配置的策略组段，在内存中识别订阅来源。应用不会修改 Surge 配置、切换代理或清空统计。

## 何时访问订阅

只有点击「读取所选额度和用量」或在粘贴链接后点击「读取订阅」，应用才会向相应地址发送 HTTPS GET 请求。每次读取只访问所选来源，不在后台轮询。你也可以跳过读取，手动填写额度和用量。

- 订阅服务器能看到请求的出口 IP、请求路径及查询参数，其中可能包含访问令牌。请只读取可信来源。当前版本固定发送 `User-Agent: Surge Mac/6.13.1`，该值不反映本机实际安装的 Surge 版本。
- 应用使用临时会话，禁用 URL 缓存、Cookie 和凭据存储，拒绝重定向，不访问响应中列出的其他链接。
- 应用最多读取 4 MiB 的 UTF-8 Surge 配置或节点列表，用节点名匹配本机代理。若响应提供 `Subscription-Userinfo` 或 `Profile-Title`，应用会尝试提取额度、已用量或建议名称。保存前可以修改。

## 账本和通知

本地账本位于 `~/Library/Application Support/Surge Quota/state.json`。应用将文件权限限制为当前用户读写，**JSON 内容未经应用加密**。请妥善保管文件及备份。

- 保存套餐名、简称、匹配前缀、额度、单位、重置规则、菜单栏及提醒设置。确认保存的套餐名可能来自策略组名、名称前缀或订阅标题。
- 保存当前周期的用量、采样时间、校准状态、已发送的提醒类型，以及用于匹配节点和计算增量的哈希标识与上次计数。
- 不将订阅链接、配置原文、订阅响应原文、原始节点列表或浏览记录写入账本。请勿在名称或前缀中填写凭据。

通知默认关闭。开启后，系统通知会显示套餐名和提醒内容。共享屏幕时也请留意菜单栏和设置窗口中显示的信息。

## 停止和删除

退出应用即可停止采集。可在「设置 → 套餐」中删除单个套餐及其本期用量。移除应用会保留账本。若要清除全部本地套餐和设置，请先关闭已启用的「登录时启动」，退出应用，确认不再需要数据后再移除上述 `Surge Quota` 文件夹。此操作不影响 Surge 或另存的备份。

如怀疑数据意外泄露，请按[安全报告说明](SECURITY.md)私下反馈。

## English

Surge Quota reads local statistics and group information using the CLI provided by Surge Mac. It has no project backend, telemetry, ads or analytics. Local scanning and metering do not contact subscription providers or modify Surge.

Only **Fetch Allowance & Usage** and **Read Subscription** request selected HTTPS URLs. The provider can see the outgoing IP address, path and query parameters, including any token. The app sends a fixed `User-Agent: Surge Mac/6.13.1`, uses an ephemeral session without cookies or stored credentials, and rejects redirects. It reads up to 4 MiB of UTF-8 Surge configuration or proxy entries and optional usage and title headers. There is no background polling.

The owner-only `state.json` file above stores **plain-text JSON**. It includes plan names, short labels, prefixes, quotas, reset rules, preferences, current usage, reminder state, hashed identifiers and previous counters. It excludes subscription URLs, raw profiles, responses, proxy lists and browsing history. Enabled notifications show the plan name.

Quit the app to stop sampling. Deleting the app leaves the ledger in place. To erase all plans and settings, disable **Open at login**, quit and remove `~/Library/Application Support/Surge Quota/` when you no longer need its contents. Backups and Surge itself are unaffected. Report suspected leaks [privately](SECURITY.md#english).
