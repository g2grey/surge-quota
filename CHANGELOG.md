# 更新记录

[English](#english)

## 1.4.1（构建 10） · 2026-12-29

[下载正式版](https://github.com/g2grey/surge-quota/releases/tag/v1.4.1) · [安装与自行构建](README.md#安装)

提供 Apple Silicon 应用包 `SurgeQuota-1.4.1-10-arm64.zip` 和 `SurgeQuota-1.4.1-10-arm64.zip.sha256`。应用采用 ad-hoc 临时签名，未经 Apple 公证。

**从 1.3.0 升级前**，请[备份旧应用和完整数据目录](README.md#升级与卸载)。套餐、设置和用量可沿用。回退到 1.3.0 并保存账本后，再次升级需要重新授权自动校准。

- **连接诊断**　区分 Surge Mac 安装、CLI 可用性、版本和连接问题。助手查询来源失败时可获得原因与最低版本提示。
- **订阅用量**　导入和手动核对时，可确认订阅中的中英文流量信息。优先使用响应头中的字节数。请留意服务商可能混用 GB 和 GiB，多台设备共用时本机只能统计经过本机 Surge 的流量。
- **[自动校准](README.md#自动校准用量)**　每个套餐默认关闭。首次开启只记录更新时间。Surge 手动或定时更新成功后，应用可能额外访问订阅地址，每个来源每 24 小时最多尝试一次。本期须有一次成功更新发生在重置超过一小时后。仅在数据完整可信时自动调高小额差异，单次上限为总额度的 1%。调低、较大差异和耗尽状态变化由你确认。
- **更新时间**　兼容 Surge Mac 6.13.1 的订阅资源列表，修复自动校准无法开启的问题。分别提示资源格式不兼容和单个订阅缺少有效更新时间。

## 1.3.0（构建 8） · 2026-12-26

[下载正式版](https://github.com/g2grey/surge-quota/releases/tag/v1.3.0) · [安装与自行构建](README.md#安装)

提供 Apple Silicon 应用包 `SurgeQuota-1.3.0-8-arm64.zip` 和 `SurgeQuota-1.3.0-8-arm64.zip.sha256`。应用采用 ad-hoc 临时签名，未经 Apple 公证。

**从 1.1.0 升级前**，请[备份旧应用和完整数据目录](README.md#升级与卸载)。原有套餐、用量和配色会保留。只要有一个套餐使用固定天数，旧版就无法读取账本。

- **重置周期**　每个套餐可选择每月固定日期，或从指定日期起每隔 1～365 个日历日重置。
- **外观**　可选择主题和菜单栏样式，预览单个套餐的配色，输入或复制 HEX 色值。界面和通知共用消耗偏快阈值，警示色可单独关闭。
- **日常查看**　拖动套餐排序，点图钉置顶。悬停菜单栏查看余额和倒计时，右键刷新或切换样式。悬停面板流量条查看日均可用量。
- **设置与校准**　悬停设置项查看说明，点击异常文字查看处理步骤。校准时若有本期旧读数，可查看差额。切换页面或退出时会提醒你确认是否放弃未保存的更改。
- **订阅隐私**　「粘贴订阅链接」移入「其他方式」。发起请求前可核对主机名并查看隐私提示。
- **AI 辅助**　可复制中英文配置或用量核对提示词。内置命令行沿用 v1，新增只读的来源和用量摘要，无需开启写入。
- **版本提醒**　检查 GitHub 正式版的功能默认关闭。开启后可在面板中忽略某一版，应用不会自动下载或安装更新。

## 1.1.0（构建 5） · 2026-12-26

- 面板新增剩余数值和行内校准。已完整绑定的单个订阅可按需核对用量，确认后才应用。
- 提供内置本机命令行。默认允许查询，可在通用设置开启校准写入。
- 区分归属冲突、计数中断、错过重置。修复新增零方向误报、编辑时跨期及降额截断问题。
- 空套餐停止后台采集，监听改为等待事件。旧账本可沿用，升级默认关闭命令行写入。

[下载正式版](https://github.com/g2grey/surge-quota/releases/tag/v1.1.0) · [安装与自行构建](README.md#安装)

提供 Apple Silicon 应用包 `SurgeQuota-1.1.0-5-arm64.zip` 和 `SurgeQuota-1.1.0-5-arm64.zip.sha256`。应用采用 ad-hoc 临时签名，未经 Apple 公证。

## 1.0.0（构建 3） · 2026-12-26

[首个公开版本](https://github.com/g2grey/surge-quota/releases/tag/v1.0.0) · [安装与自行构建](README.md#安装)

- **菜单栏**　用进度条、首字母或双行样式常显最多三个套餐。展开后查看全部套餐，对照剩余流量和本期剩余时间。
- **添加套餐**　从当前 Surge 配置批量导入、粘贴 HTTPS 订阅链接或手动添加。可选一次性读取额度和用量，缺失读数可稍后校准。
- **本机计量**　按已归属代理的上传和下载增量估算用量。按套餐设置 GB 或 GiB、重置规则和时区，支持用已用量或剩余量校准。高速传输时自动加快刷新。
- **提醒**　可开启低余额、消耗过快和额度耗尽通知。通知和登录启动默认关闭。

提供 Apple Silicon 应用包 `SurgeQuota-1.0.0-3-arm64.zip` 和 `SurgeQuota-1.0.0-3-arm64.zip.sha256`。应用采用 ad-hoc 临时签名，未经 Apple 公证。计量限本机可归属的代理流量，按 1 倍估算，服务商账单可能有差异。

## English

### 1.4.1 (build 10) · 2026-12-29

[Download release](https://github.com/g2grey/surge-quota/releases/tag/v1.4.1) · [Installation and source builds](README.en.md#install)

The Apple silicon app is available as `SurgeQuota-1.4.1-10-arm64.zip` with a matching `SurgeQuota-1.4.1-10-arm64.zip.sha256` checksum. It is ad-hoc signed and has not been notarized by Apple.

**Before upgrading from 1.3.0**, [back up the old app and the entire data folder](README.en.md#upgrade-and-uninstall). Plans, settings and usage carry over. If you save the ledger in 1.3.0 after rolling back, opt in to automatic adjustments again when you upgrade.

- **Diagnostics** — Distinguish installation, CLI availability, version and connection issues. Assistants can get a reason and minimum version when source discovery fails.
- **Subscription usage** — Confirm Chinese or English usage text during import and manual checks. Byte counts in response headers take priority. Providers may mix GB and GiB. For shared subscriptions, the app only meters traffic through Surge on this Mac.
- **[Automatic adjustments](README.en.md#automatically-adjust-usage)** — Off by default for each plan. Enabling records only the update time. After a successful manual or scheduled update in Surge, the app may make one extra request, at most once per source every 24 hours. Each cycle requires a successful update more than one hour after reset. Only verified small increases of up to 1% of the allowance apply automatically. Decreases, larger differences and changes in depletion status require confirmation.
- **Update times** — Fixed a problem enabling automatic adjustments with the Surge Mac 6.13.1 resource list. Separate messages explain an unrecognized format and a missing valid update time.

### 1.3.0 (build 8) · 2026-12-26

[Download release](https://github.com/g2grey/surge-quota/releases/tag/v1.3.0) · [Installation and source builds](README.en.md#install)

The Apple silicon app is available as `SurgeQuota-1.3.0-8-arm64.zip` with a matching `SurgeQuota-1.3.0-8-arm64.zip.sha256` checksum. It is ad-hoc signed and has not been notarized by Apple.

**Before upgrading from 1.1.0**, [back up the old app and the entire data folder](README.en.md#upgrade-and-uninstall). The upgrade keeps your plans, usage and colors. Earlier versions cannot read the ledger if any plan uses a fixed number of days.

- **Reset cycles** — Choose a day of the month for each plan or reset every 1–365 calendar days from a date you specify.
- **Appearance** — Choose a theme and menu bar style, preview individual plan colors, and enter or copy HEX values. The display and alerts share a high usage threshold. You can turn off warning colors independently.
- **Everyday use** — Drag to reorder plans or click the pin to keep a plan visible. Hover over the menu bar for balances and countdowns, right-click to refresh or switch styles, and hover over a bar in the panel for a daily budget.
- **Settings and usage** — Hover over settings for help. Click a warning for recovery steps. After an adjustment, see the difference if an earlier reading exists for this cycle. The app prompts you about unsaved edits before you leave a page or quit.
- **Subscription privacy** — Find Paste Subscription Link under More. Check the host and read the privacy notice before sending a request.
- **AI assistance** — Copy setup and usage prompts in English or Chinese. The built-in CLI v1 now offers read-only summaries of subscription sources and usage. Both work with writes off.
- **Update checks** — Checks for stable GitHub releases are off by default. If you opt in, you can skip a version in the panel. The app never downloads or installs updates automatically.

### 1.1.0 (build 5) · 2026-12-26

- View the remaining amount and adjust usage inline. Check a single eligible subscription on demand and review its reading before applying.
- Query usage through the built-in local CLI. Calibration writes require opting in under General.
- Distinguish conflicts, gaps and missed resets. Protect edits across resets and quota reductions and avoid false alerts for new zero counters.
- Stop background sampling without plans and wake the listener on events. Existing ledgers remain readable with CLI writes off by default.

[Download release](https://github.com/g2grey/surge-quota/releases/tag/v1.1.0) · [Installation and source builds](README.en.md#install)

The Apple silicon app is available as `SurgeQuota-1.1.0-5-arm64.zip` with a matching `SurgeQuota-1.1.0-5-arm64.zip.sha256` checksum. It is ad-hoc signed and has not been notarized by Apple.

### 1.0.0 (build 3) · 2026-12-26

[First public release](https://github.com/g2grey/surge-quota/releases/tag/v1.0.0) · [Installation and source builds](README.en.md#install)

- Show up to three plans in the menu bar using Progress, Initials or Two lines. Open the panel to compare remaining data and time for all plans.
- Import from the active Surge profile, paste an HTTPS subscription link or add a plan manually. Fetch allowances and usage on demand or enter them yourself. You can set starting usage later.
- Estimate usage from local proxy uploads and downloads. Configure units, reset schedules and time zones per plan. Adjust used or remaining data and get faster updates during heavy transfers.
- Opt into low balance, high usage and exhausted allowance alerts. Notifications and launch at login are off by default.

The Apple silicon app is available as `SurgeQuota-1.0.0-3-arm64.zip` with a matching `SurgeQuota-1.0.0-3-arm64.zip.sha256` checksum. It is ad-hoc signed and has not been notarized by Apple. Usage estimates count local, attributable proxy traffic at a 1× rate. Provider totals can differ.
