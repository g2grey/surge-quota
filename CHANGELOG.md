# 更新记录

[English](#english)

## 1.0.0（构建 3） · 2026-12-26

[首个公开版本](https://github.com/g2grey/surge-quota/releases/tag/v1.0.0) · [安装与自行构建](README.md#安装)

- **菜单栏**　用进度条、首字母或双行样式常显最多三个套餐。展开后查看全部套餐，对照剩余流量和本期剩余时间。
- **添加套餐**　从当前 Surge 配置批量导入、粘贴 HTTPS 订阅链接或手动添加。可选一次性读取额度和用量，缺失读数可稍后校准。
- **本机计量**　按已归属代理的上传和下载增量估算用量。按套餐设置 GB 或 GiB、重置规则和时区，支持用已用量或剩余量校准。高速传输时自动加快刷新。
- **提醒**　可开启低余额、消耗过快和额度耗尽通知。通知和登录启动默认关闭。

提供 Apple Silicon 应用包 `SurgeQuota-1.0.0-3-arm64.zip` 和 `SurgeQuota-1.0.0-3-arm64.zip.sha256`。应用采用 ad-hoc 临时签名，未经 Apple 公证。计量限本机可归属的代理流量，按 1 倍估算，服务商账单可能有差异。

## English

### 1.0.0 (build 3) · 2026-12-26

[First public release](https://github.com/g2grey/surge-quota/releases/tag/v1.0.0) · [Installation and source builds](README.en.md#install)

- Show up to three plans in the menu bar using Progress, Initials or Two lines. Open the panel to compare remaining data and time for all plans.
- Import from the active Surge profile, paste an HTTPS subscription link or add a plan manually. Fetch allowances and usage on demand or enter them yourself. You can set starting usage later.
- Estimate usage from local proxy uploads and downloads. Configure units, reset schedules and time zones per plan. Adjust used or remaining data and get faster updates during heavy transfers.
- Opt into low balance, high usage and exhausted allowance alerts. Notifications and launch at login are off by default.

The Apple silicon app is available as `SurgeQuota-1.0.0-3-arm64.zip` with a matching `SurgeQuota-1.0.0-3-arm64.zip.sha256` checksum. It is ad-hoc signed and has not been notarized by Apple. Usage estimates count local, attributable proxy traffic at a 1× rate. Provider totals can differ.
