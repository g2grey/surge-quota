# 隐私说明

[English](#english)

Surge Quota 在你的 Mac 上估算套餐用量。无需账号，没有项目后端、广告、遥测或第三方分析。**手动添加、从 Surge 扫描当前配置和日常计量都不需要向服务商发起请求。**

## 读取哪些数据

应用通过本机 `surge-cli` 读取策略组、节点和分节点流量统计。累计上传和下载字节用于计量，实时速率用于调整刷新频率。导入、核对已绑定套餐或执行 `discover --json` 时还会按需读取当前配置的策略组段，在内存中识别订阅来源。应用不会修改 Surge 配置、切换代理或清空统计。

## 何时访问订阅

优先使用「从 Surge 导入」或「手动添加」。如果需要「其他方式 → 粘贴订阅链接」，请将链接粘贴到应用的遮蔽输入框，不要发给助手。粘贴本身不会发起请求。读取前仅显示目标主机名供你核对，路径和查询参数保持隐藏。请留意剪贴板历史或同步服务可能保留原链接。

手动读取时，点击「读取所选额度和用量」、粘贴链接后点击「读取订阅」，或核对单个套餐时点击「读取用量」，应用才会向相应地址发送 HTTPS GET 请求。每次读取只访问所选来源，不在后台轮询。你也可以跳过读取，手动填写额度和用量。

- 订阅服务器能看到请求的出口 IP、请求路径及查询参数，其中可能包含访问令牌。请只读取可信来源。当前版本固定发送 `User-Agent: Surge Mac/6.13.1`，该值不反映本机实际安装的 Surge 版本。
- 应用使用临时会话，禁用 URL 缓存、Cookie 和凭据存储，拒绝重定向，不访问响应中列出的其他链接。
- 应用最多读取 4 MiB 的 UTF-8 Surge 配置或节点列表，用节点名匹配本机代理。若响应提供 `Subscription-Userinfo` 或 `Profile-Title`，应用会尝试提取额度、已用量或建议名称。保存前可以修改。

核对已有套餐时，应用先在本机查找当前订阅来源，仅显示主机名。组名相同不代表订阅地址一直没变。请先核对来源。读取后可放弃应用读数，已经发出的请求无法撤回。

仅在没有完整字节读数时，应用可能在内存中从同一响应的代理名称或说明行提取简体中文、繁体中文或英文数值。核对单位和含义后，点「填入」才会填入空白字段。不会把文字送给外部服务，文字不能用于自动校准。

## 可选的自动校准

新装和新增套餐默认关闭，升级保留已有的有效授权。点套餐名称进入「自动校准」仅查看本机状态。选择「开启自动校准…」后，在本机核实单一来源，再单独确认当前主机和额外请求。开启只在本机建立基准。有授权时，应用随成功采样检查本机资源更新时间。只有新的手动或定时更新在本期开始超过一小时后成功，且晚于最近校准，才可能重新检查策略组并向获准的完整地址额外发送一次上述 HTTPS GET。链接变化（即使主机相同）、归属不明或无法验证更新时间时不访问新来源。应用不触发 Surge 更新，不轮询服务商。

每个来源任意 24 小时最多一次自动尝试，失败也计入。以最近一次尝试为起点，期间发生的更新即使稍后才发现也不会补发。手动读取不受此限制。关闭立即阻止新请求和写入并取消在途任务，已发送的请求无法收回。编辑中也可以单独关闭，放弃编辑不会恢复授权。若保存关闭失败，本次运行仍暂停，重启前请重试。此授权独立于版本检查和命令行写入。

- 账本保存不透明的资源及绑定标识、随机授权标记、本期最近核对和自动调整时间、调整量，以及用于识别上期重复读数的不透明摘要。摘要随下次重置替换，撤销授权后清除。待核对读数只在内存中保留。
- 同目录的 `auto-calibration.json` 仅当前用户可读写（0600），保存不透明标识、已见成功时间和最近尝试时间。它不能单独恢复授权。来源仍有授权时保留最近一次尝试时间，用于判断迟发现的更新。关闭、删除或改绑后移除对应基准。来源不再使用时，已满 24 小时的尝试记录在本次或后续授权变更时清理。缺失或损坏时暂停自动请求。若需清除记录，请先关闭所有套餐的自动校准，退出后删除此文件。删除整个数据目录也会删除账本。

## 可选的更新检查

「设置 → 通用 → 允许检查更新」在首次安装和从 1.1.0 升级时均默认关闭。关闭时不为检查更新创建网络会话或探测网络。开启后可手动检查，应用也会在启用、启动、唤醒、展开面板或到期时检查，自动尝试间隔至少 24 小时。手动检查会重新计算间隔。关闭会立即取消调度和在途请求，已经发出的请求无法撤回。若关闭偏好保存失败，本次运行仍暂停检查，重启前请重试。

- 只向 `https://api.github.com/repos/g2grey/surge-quota/releases/latest` 发送 GET。固定使用 `User-Agent: SurgeQuota`、`Accept: application/vnd.github+json` 和 `Accept-Encoding: identity`。GitHub 可见出口 IP。请求不含账户凭据、设备标识、应用版本、套餐或 Surge 配置。使用临时会话，禁用 Cookie 和本地缓存，拒绝重定向，响应上限 256 KiB。
- 只使用正式版的版本号。点「查看」才通过默认浏览器打开 GitHub 发布页，浏览器沿用自身的登录状态和隐私设置。应用不下载或安装更新。
- 开关保存在账本中。同目录下的 `update-check.json` 仅保存最近尝试时间、限流期限、已忽略和已发现的版本号。关闭时清除已发现的版本，保留限频和忽略记录。退出后可单独删除此文件以清除检查记录，也可按下文删除整个数据目录。更新开关不控制用户主动发起的订阅读取。

## 使用 Agent 辅助配置

可从「套餐 → 其他方式」或校准弹窗打开 AI 助手指引。关闭说明不会修改剪贴板。「复制配置提示词」和「复制核对提示词」只将操作指引写入剪贴板，不含你的配置或用量。复制不会查询数据、连接 AI 服务或授予权限。你可以只接受文字指导。

应用安装在默认位置时，提示词还会列出一条可选的本机只读命令。提示词要求助手先说明数据范围和云端处理风险，单独询问并等你明确回复「查一次本机摘要」后才执行一次。拒绝或查询失败时应继续提供界面指导。

- **添加套餐**时，`discover --json` 返回所有候选来源的序号、匹配节点数和是否支持在线读取。它只扫描本机，不访问订阅。失败时可能附带固定原因码和最低版本要求，不返回本机版本。
- **核对用量**时，`status --redacted --json` 返回**全部已保存套餐**的序号、单位、额度、已知的用量和余量，以及读数状态。

两种摘要均不含名称、ID、链接、令牌或具体时间。**节点数和用量数字仍可能被助手上传或保存。** 提示词无法约束第三方程序的权限和行为。请只使用你信任的助手，不要分享订阅链接、凭据、原始配置或完整命令输出。

## 本机命令行

同一 macOS 用户下的进程默认可以通过完整查询 `status --json` 获取套餐 ID、名称、额度、用量、采样及重置时间、读数状态。两种用量查询在应用运行时通过用户私有目录中的 Unix 套接字通信，不开放网络端口。退出后只能读取标为过期的磁盘快照。来源扫描独立运行，无需打开 Surge Quota。

「允许本机命令行写入」默认关闭。开启后，**该用户下的任意程序**都可以通过完整查询获取短期操作令牌并校准本地用量。应用只在内存中保存令牌，用于防止过期写入和重复提交。关闭开关会使这些令牌失效。请勿将命令输出贴入日志或公开反馈。

## 账本和通知

本地账本位于 `~/Library/Application Support/Surge Quota/state.json`。应用将文件权限限制为当前用户读写，**JSON 内容未经应用加密**。请妥善保管文件及备份。

- 保存套餐名、简称、匹配前缀、额度、单位、重置规则、配色、菜单栏及提醒设置。确认保存的套餐名可能来自策略组名、名称前缀或订阅标题。
- 保存当前周期的用量、采样时间、校准状态、最近校准及本次计量异常的首次发现时间、已发送的提醒类型，以及用于匹配节点和计算增量的哈希标识与上次计数。
- 不将订阅链接、配置原文、订阅响应原文、原始节点列表或浏览记录写入账本。请勿在名称或前缀中填写凭据。

通知默认关闭。开启后，系统通知会显示套餐名和提醒内容。共享屏幕时也请留意菜单栏和设置窗口中显示的信息。

## 停止和删除

退出应用即可停止采集。可在「设置 → 套餐」中删除单个套餐及其本期用量。移除应用会保留账本。若要清除全部本地套餐和设置，请先关闭已启用的「登录时启动」，退出应用，确认不再需要数据后再移除上述 `Surge Quota` 文件夹。此操作不影响 Surge 或另存的备份。

如怀疑数据意外泄露，请按[安全报告说明](SECURITY.md)私下反馈。

## English

Surge Quota reads local statistics and group information using the CLI provided by Surge Mac. It has no project backend, telemetry, ads or analytics. Local scanning and metering do not contact subscription providers or modify Surge.

Prefer **Import from Surge** or **Add Manually**. If you need **More → Paste Subscription Link**, paste into the app’s masked field. Pasting does not send a request. Check the preview, which shows only the destination host and hides the path and query. Clipboard history or sync services may retain the original link.

For manual reads, **Fetch Allowance & Usage**, **Read Subscription** and **Fetch usage** request selected subscription URLs. For existing plans, check the current host first. A group name can outlive its subscription URL. Discarding a reading cannot undo a request. The provider can see the outgoing IP address, path and query parameters, including any token. The app sends a fixed `User-Agent: Surge Mac/6.13.1`, uses an ephemeral session without cookies or stored credentials, and rejects redirects. It reads up to 4 MiB of UTF-8 Surge configuration or proxy entries and optional usage and title headers. Subscriptions are never polled in the background.

If byte fields are incomplete, the app may extract Simplified Chinese, Traditional Chinese or English amounts from proxy names or comments in that same response. This happens locally in memory. Verify units and meaning before choosing **Fill in**. Text never authorizes an automatic adjustment.

**Automatically adjust usage** is off for new installs and new plans. Upgrades keep existing valid permissions. Opening **Automatic Adjustments** in plan details only shows local status. Choose **Enable Automatic Adjustments…** to verify the source locally, then review the host and extra request. Turning it off while editing is independent of the draft. Discarding edits cannot reinstate permission. Enabling only establishes a local baseline. For enabled plans, successful samples can check local resource times. A new scheduled or manual Surge update must succeed more than one hour after reset and after the last calibration. Once reverified against local groups, the exact authorized URL may receive one additional HTTPS GET as described above. A changed URL, even on the same host, requires fresh consent. Unverified ownership or update times block requests. The app never refreshes Surge subscriptions.

Each source allows one automatic attempt per rolling 24 hours, failures included. Updates during that interval are skipped even if discovered later. Manual reads are independent. Turning off blocks further automatic requests and writes and cancels outstanding work. Sent requests cannot be recalled. If saving fails, checks stay paused for this session. Retry before restarting. Update checks and CLI writes have separate switches.

The ledger holds opaque resource and binding identifiers, a random consent identifier, current-cycle check and adjustment times and amount, and an opaque comparison value for detecting repeated prior-cycle usage. The comparison value is replaced at reset and cleared on revocation. Pending readings stay in memory. The owner-only (0600) file `auto-calibration.json` holds opaque identifiers, last seen update times and recent attempts. It cannot grant consent. The last attempt time is retained for each authorized source to evaluate late observations. Disabling, deleting or rebinding removes the corresponding baseline. Once a source is unused, its attempt record is removed on a consent change at least 24 hours after the attempt. Missing or damaged records block automatic requests. Disable all automatic adjustments and quit before removing this file to erase these records.

**Allow update checks** is off for new installs and upgrades from 1.1.0. When off, the app opens no session and makes no network probes for updates. When on, manual checks and automatic checks use the same endpoint. Enabling, launching, waking, opening the panel or reaching the next deadline can trigger an automatic check if at least 24 hours have passed since the last attempt. Disabling cancels scheduling and pending checks immediately. Sent requests cannot be recalled. If saving fails, checks stay paused for this run. Retry before restarting.

The app sends a GET only to `https://api.github.com/repos/g2grey/surge-quota/releases/latest` with `User-Agent: SurgeQuota`, `Accept: application/vnd.github+json` and `Accept-Encoding: identity`. GitHub sees the public IP. No credentials, device ID, app version, plans or Surge configuration are sent. The temporary session rejects redirects, uses no cookies or local cache, and reads up to 256 KiB. Only a stable release number is used. **View** opens its GitHub page in your browser under your browser’s own privacy settings. The app never downloads or installs updates.

The ledger stores the opt-in. Alongside it, `update-check.json` holds only the last attempt, rate limit deadline and skipped and available versions. Turning checks off clears the available version while keeping the skip and timing records. Quit and remove this file to clear those records. Subscription requests remain under your separate control.

Open the AI guide from **Plans → More** or the adjustment dialog. Closing it leaves the clipboard unchanged. **Copy setup prompt** and **Copy usage prompt** put instructions on the clipboard without your settings or usage. Copying runs no queries, contacts no AI service and grants no permissions. You can use text guidance alone.

At the default installation path, each prompt includes one optional read-only command. It instructs the assistant to explain the scope and cloud processing risk, ask separately and wait for your exact reply “Check once” before running it once. If you decline or the query fails, the assistant should continue with interface guidance.

- `discover --json` scans the active local Surge profile without contacting providers. It returns each candidate’s list number, matched proxy count and whether online fetching is supported. Failures can include a fixed reason code and minimum version, never the installed version.
- `status --redacted --json` returns list numbers, units, allowances, available usage and remaining amounts, and reading status for **all saved plans**.

Both summaries omit names, IDs, URLs, tokens and timestamps. **An assistant may still upload or retain counts and usage figures.** A prompt cannot enforce permissions or control third-party tools. Use only trusted assistants. Never share subscription links, credentials, raw profiles or full command output.

Local programs running as your macOS user can query plan IDs, names, quotas, usage, timestamps and reading status with `status --json`. Both status commands use a Unix socket in a private directory with no network port, or a read-only disk snapshot marked stale while the app is closed. Discovery runs independently of the Surge Quota GUI. **Allow local CLI writes** is off by default. Enabling it allows any program running as this user to obtain short-lived operation tokens with the full status command and calibrate usage. In-memory tokens protect against duplicate and stale edits. Turning writes off invalidates them. Keep command output private.

The owner-only `state.json` file above stores **plain-text JSON**. It includes plan names, short labels, prefixes, quotas, reset rules, colors, preferences, current usage, calibration and issue timestamps, reminder state, hashed identifiers and previous counters. It excludes subscription URLs, raw profiles, responses, proxy lists and browsing history. Enabled notifications show the plan name.

Quit the app to stop sampling. Deleting the app leaves the ledger in place. To erase all plans and settings, disable **Open at login**, quit and remove `~/Library/Application Support/Surge Quota/` when you no longer need its contents. Backups and Surge itself are unaffected. Report suspected leaks [privately](SECURITY.md#english).
