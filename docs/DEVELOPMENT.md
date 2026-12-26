# 架构、计量与测试

Surge Quota 用 Swift 6、SwiftPM、AppKit 和 SwiftUI 构建。应用从本机 Surge 读取末级代理节点的累计字节，按套餐归属计算增量。速率事件只决定下次采样时间。界面操作和默认值见[产品行为说明](PRD.md)，打包步骤见[自行构建](../README.md#自行构建)。

## 1. 模块与数据流

[Package.swift](../Package.swift) 定义四个模块。改动时可从下表找到对应实现和离线测试。

| 模块 | 职责 | 测试入口 |
| --- | --- | --- |
| [QuotaSurge](../Sources/QuotaSurge/) | 定位和调用 CLI，将累计计数、节点目录和速率事件转换为内存数据。按用户请求扫描或读取订阅。 | [CLI、来源识别和订阅响应](../Tests/QuotaSurgeTests/) |
| [QuotaCore](../Sources/QuotaCore/) | 计算归属、周期、用量、提醒和刷新间隔。管理账本与状态文件。 | [计量、导入与恢复](../Tests/QuotaCoreTests/) |
| [QuotaPreferences](../Sources/QuotaPreferences/) | 编辑套餐、换算单位、预览节点匹配、核对导入项。保存前的修改保留在草稿中。 | [输入、换算和草稿校验](../Tests/QuotaPreferencesTests/) |
| [SurgeQuota](../Sources/SurgeQuota/) | 协调采样、睡眠和唤醒，更新菜单栏、面板和设置，接入系统通知与登录启动。 | [集成和菜单栏](../Tests/SurgeQuotaTests/) |

[Controller](../Sources/SurgeQuota/Controller.swift) 在主线程协调界面和任务。一次常规采样先记下账本版本，再由 `SurgeClient` 取得带时间戳的 `Sample`。[Journal](../Sources/QuotaCore/Journal.swift) 串行处理样本和编辑，将新快照交给界面。计量计算接收显式的时间和读数，测试可直接重放连续样本。

## 2. 采样和归属

### 读取本机 Surge

[CLI 适配层](../Sources/QuotaSurge/CLIProcess.swift) 从系统和用户的应用目录及系统登记的位置查找 Surge，核对应用标识和包内 `Contents/Applications/surge-cli` 路径。直接传递参数数组，不依赖终端的 `PATH`。下表列出应用内部使用的 [Surge CLI](https://manual.nssurge.com/tools/cli.html) 接口。输出可能含私人数据，开发和复现问题时用合成输入，切勿粘贴原文。

| 接口 | 用途 |
| --- | --- |
| `--raw dump traffic-stat 'POLICY-NAME::'` | 从 `result` 读取每个完整方向键的非负整数 `total`。只有这里的累计值可以产生用量增量。 |
| `dump traffic-stat 'POLICY-NAME::'` | 关联名称和完整计数键。只取标题末尾方括号内的键，名称本身可能带方括号。 |
| `--raw dump policy-group-sub-policies` | 展开嵌套策略组，识别末级代理、所属组和同名歧义。 |
| `--raw watch traffic` | 从 `connector` 读取已归属代理的 `inCurrentSpeed` 和 `outCurrentSpeed`，控制刷新频率。 |
| `--raw dump traffic` | 监听不可用时，在累计采样成功后尝试获取分策略速率。 |
| `profile section get "Proxy Group"` | 仅在导入或用户核对已有套餐时检查当前配置的订阅来源。 |

[SurgeClient](../Sources/QuotaSurge/SurgeClient.swift) 分开验证累计统计和速率事件。有效的空 `result` 允许建立空基线。无输出、结构缺失、超时或命令失败时保留上次成功的账本和采样时间。监听确认只表示已订阅事件，不能替代有效的速率帧。监听累计值、接口汇总、组汇总和速率积分都不用于记账。

### 从策略组到方向键

1. [策略组可复用其他组](https://manual.nssurge.com/policy-groups/policy-including.html)。展开时防止循环并排除直连等内建策略。没有策略组时也能使用统计中已观察到的独立代理。映射缓存有效期为 60 秒，遇到新键、显示名变化或主动要求重新核对时提前刷新。
2. [归属规则](../Sources/QuotaCore/Ledger.swift) 优先采纳手动指定的单个节点，再看组和前缀。同套餐重复命中合并，同一优先级下跨套餐冲突的节点排除并提示。不能解析的键、组汇总和无法区分的同名节点不计。Smart 切换按每个末级节点的实际增量分别计算。
3. 账本使用稳定的套餐 ID。节点和组由名称派生不透明标识。每个方向的基线使用完整计数键和可用的 `lineHash` 派生标识。名称相同也可能出现新键，不能据此拼接两段计数。
4. 保存归属变更时先取得新快照，按旧规则结算，再用同一快照为新规则建立基线。校准也同步保存本期用量与新基线。取样或提交失败时保留原配置。

### 按需导入订阅

- [本机扫描](../Sources/QuotaSurge/SourceScan.swift) 按独立的 `policy-path` 合并来源，核对名称前缀和末级成员。包含显式成员、引用其他组或包含全部代理的混合组不自动绑定。组绑定跟随成员变化。
- [订阅读取](../Sources/QuotaSurge/SubscriptionTransport.swift) 只向用户选定的 HTTPS 地址发送 GET。临时会话禁用缓存、Cookie 和凭据复用，拒绝重定向。请求超时 8 秒，资源超时 12 秒，响应体上限 4 MiB。链接、配置和原始响应不进账本、CLI 参数或日志。
- [响应解析](../Sources/QuotaSurge/SubscriptionPayload.swift) 识别 Surge 代理列表，不跟随嵌套资源。`Subscription-Userinfo` 中正数 `total` 提供额度，`upload` 和 `download` 都有效时才相加并按总额封顶。首次导入忽略 `expire`。批量读取时各来源独立返回结果，缺失用量不填零。
- 粘贴地址与已知来源一致且至少一个成员可核实时才绑定组。只有名称可用时，单节点列表要求该节点命中，多节点列表要求至少两个本机匹配项。匹配项与已知来源重叠时拒绝推断。其余候选默认不勾选，需用户确认。
- 保存前重新采样并核对来源。按名称确认的节点、所属组和方向键映射必须与预览一致，累计数字允许增长。即使手动编辑能指定单个节点优先归属，导入也不能抢占已分配的节点。[批量导入](../Sources/QuotaCore/Import.swift) 对选中项共用一份快照，统一校验后一次提交。任一项失败时原账本不变。

### 已有套餐的读数

打开校准页时仅在本机检查独立组。用户确认当前主机并主动读取时，核对组集合、来源、前缀、成员、节点身份和实际归属。禁止混合手选或前缀规则。每次仅 GET 一个来源，要求返回的代理列表覆盖本地成员，三项字节数有效，额度完全相同。缺失或为零的 `expire` 不判断到期，过期、格式错误或重复字段拒绝校准。超额按耗尽预览。

网络等待不占编辑锁。响应后重新采样，在内存中跟踪确认前的有效增量。预览使用同一份本机样本估算差额，确认前重新检查来源与归属。任一中间样本回退、方向键不连续、切换周期或期间改过该套餐均拒绝旧结果。放弃时丢弃临时状态。

## 3. 计量与恢复

### 同一周期内

额度和用量用整数字节保存。1 GB 为 10⁹ 字节，1 GiB 为 2³⁰ 字节。输入时检查范围和溢出，显示取整不回写。

```text
单键新增量 = 当前 total − 上次 total     仅限同一方向、身份连续且未回退
本期已用量 = min(总额度, 已用量 + 已确认归属的各键新增量之和)
剩余流量比例 = (总额度 − 本期已用量) / 总额度
剩余时间比例 = (下次重置 − 当前时刻) / (下次重置 − 上次重置)
```

- 每次加法前按剩余额度限制增量，防止整数溢出。即使用量封顶也要推进所有有效键的基线。之后调高额度不会恢复先前超额的部分。
- 在已校准的套餐中，单键消失时不扣减用量。首次出现、消失后重现、身份变化或计数回退的键只建基线，并标记可能漏计。仅当旧键全部连续，新增键全为零且没有归属冲突或未识别计数时，新增键不触发漏计提示。已有提示不会因此清除。其余连续键照常累加。
- 整次采样失败时不推进基线。同周期恢复后只对连续键补差一次。重复或早于该套餐最近采样时间的读数不再结算。

### 重置边界

[Cycle](../Sources/QuotaCore/Cycle.swift) 按套餐时区和原定日期分别计算相邻两个月的重置时刻。周期左闭右开，按真实秒数计算剩余比例。短月取月末，次月恢复原设日期。夏令时缺失的时刻取下一个有效时刻，重复时刻取第一次。

[重置调度](../Sources/SurgeQuota/ResetSchedule.swift) 保留各套餐的重置时刻。采样失败进入退避后，仍为尚未到期的套餐按时安排采样。唤醒时只排除睡眠中已经错过的时刻。

通常在重置后 3 秒内开始查询或取得跨期快照时匹配该时刻。如果重置前已经读到计数，但解析、保存等后续操作占用了采样时段，结束后立即补采。补采失败或进入睡眠就取消这次机会。账本逐套餐核对重置时刻，样本必须落在对应新周期的前 30 秒内。

- 有效边界样本为到期套餐建立新基线，已校准过的套餐从零开始新周期并重置提醒记录。跨越边界的差值无法可靠拆分，整段不计入新周期。
- 睡眠、离线或查询失败导致错过边界时，以恢复后的首个有效样本重建基线。受影响的套餐标记可能漏计，暂停展示余额和发送提醒，直到重新校准或下次采到有效重置边界。从未校准的套餐仍需用户确认初始用量。其他套餐独立结算。

### 并发和保存

`Journal` 在账本副本上处理修改。已取消的查询或账本版本过期的结果不提交。编辑、跨期和产生提醒时立即保存，常规采样按 60 秒合并写入，睡眠和退出时尝试写回。写入失败会向界面报告错误。

[StateFile](../Sources/QuotaCore/StateFile.swift) 在 `~/Library/Application Support/Surge Quota/` 下使用 `.instance` 锁限制并发写入。目录和文件创建权限分别为 `0700` 和 `0600`。`state.json` 是带版本的明文文件，包含设置、用户确认的名称与匹配规则、本期用量、采样时间、不透明基线和提醒状态。写入同目录临时文件，完成同步后原子替换。加载时检查权限、格式和账本一致性，损坏或无法识别的文件不会被静默覆盖。

旧版账本继续使用格式 1。缺失写入开关按关闭处理，旧异常标记没有详细原因时显示通用提示。写入前按套餐核对编辑版本与草稿周期，普通采样不改变编辑版本。设置窗口关闭会取消所属的导入和读取任务、卸载视图。旧编辑器的延迟回调不能结束新会话。降额按最新样本检查截断确认。其他套餐的有效边界样本在校准或导入时也按原规则结算。

## 4. 刷新和系统集成

- [动态刷新](../Sources/QuotaCore/RefreshRate.swift) 空套餐不启动后台采样和监听。首次手动选择节点时按需查询。定时采集只合计已归属代理的上下行速率。空闲时目标间隔为 60 秒，达到 1,000,000 字节/秒时切为 5 秒，高速且面板展开时为 1 秒。连续低于阈值 15 秒后恢复低频。展开面板会请求刷新，常规查询不重叠。实际间隔受 CLI 耗时和失败重试影响。
- **子进程**　累计查询默认超时 8 秒，输出上限 16 MiB。最多一个监听进程，逐行解析，单帧上限 2 MiB，收到完整行后等待下一帧的时限为 60 秒。监听同时等待输出和取消管道，按剩余时限休眠。断流后退避重连，退出时仅回收自身子进程。标准输出在内存解析，标准错误丢弃。
- **系统集成**　应用使用 `NSStatusItem` 显示菜单栏。应用在用户启用提醒时申请[通知权限](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications)，通过 [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice) 管理登录启动。提醒按套餐、周期和类型去重，同时越过多个阈值时只发送优先级最高的一条，并记录所有已触发类型。

### Agent CLI

Use the executable path copied from Settings → General as a single argument. No separate installation or PATH changes are needed. For the default app location, a read looks like this.

```sh
"/Applications/Surge Quota.app/Contents/MacOS/SurgeQuota" status --json
```

- Exit 0 means success. Read one JSON object from stdout. Version 1 has `version`, `ok` and, on query, `source` (live or disk), `stale` and `plans`. Entries contain `id` (UUID), `name`, `unit`, `quotaBytes`, `resetAt`, `uncertain` and optional `usedBytes`, `remainingBytes`, `sampledAt`, `reason` and `token`. Times are ISO 8601. Missing usage is unknown. Zero is a valid reading. Check timestamps and warnings before use. Disk snapshots are always stale.
- With the GUI running and local writes enabled, choose a plan by UUID. Run `calibrate <UUID> --used <decimal> --unit GiB` or substitute `--remaining` and/or `GB`. Send that entry’s token as one line via stdin. Never log it or pass it in argv. Use `--confirm-zero` only for an intentional zero used amount. This sets an absolute reading at a fresh local sample.
- Tokens are in-memory concurrency checks, valid for at most 120 seconds. They can expire earlier on eviction, edits, reset, disabling writes, sleep or restart. Any process with the same user ID can query and, if enabled, calibrate. No subscription fetches or direct file writes are available.
- On failure, exit 1 and inspect `error`. For `busy`, `stale` or `outcomeUnknown`, query again and verify the latest state before deciding whether to proceed. Never blindly retry a write. If the running app cannot answer, the CLI fails without using an old disk snapshot.

## 5. 开发验证

项目使用 Swift Package Manager，无第三方包依赖。在 macOS 上使用带 Swift 6 和 macOS SDK 的 Xcode 工具链。从仓库根目录运行测试和 Release 构建，涉及并发、采集或状态恢复时追加线程检查。

```sh
swift test
swift build -c release
swift test --sanitize=thread
```

离线测试无需运行 Surge 或访问服务商。修复缺陷时先用合成数据复现，再验证修复和失败后的恢复路径。可参考[导入用例](../Tests/QuotaSurgeTests/ImportDiscoveryTests.swift)中的替身进程和模拟订阅响应。账本测试使用独立临时目录和可控时钟。

运行应用需要 Surge Mac。按[打包脚本](../scripts/package.sh)的要求传入尚不存在的绝对输出路径。脚本生成临时签名的应用 ZIP 和校验文件，不会安装或启动应用。**更换解压目录无法隔离账本。** 请用独立的 macOS 测试账户和虚构数据试运行。不要为复现问题切换策略、重启 Surge、刷新订阅、清空统计或制造真实下载流量。

以下回归检查包含离线算例及需要在应用包中核对的界面行为。字节算例的额度除特别注明外均大于测试用量。实际验证范围以对应版本说明为准。

| 场景 | 输入与预期 |
| --- | --- |
| 首次校准 | 结构有效的空集合允许以用户填写的 40 字节和空基线开始。无输出、字段缺失或命令失败均不能接受校准。首次出现的新键不得把历史值记到 40 上。 |
| 订阅导入 | 合成配置覆盖相同链接多组、前缀、过滤、混合组、过期订阅、超额、切换配置、重复导入及回滚。用替身 CLI 和网络响应验证两种入口的归属与基线一致，默认无联网，敏感数据不进账本。 |
| 解析与去重 | 带方括号的同一节点同时出现在两组。入站 100→130、出站 40→45，总共增加 35 字节。直连、未知键和跨套餐冲突贡献 0。 |
| 换节点与回退 | 一键 80→2，另一键 20→27。只增加 7，回退键以 2 重建。补测新键、消失再出现、改名、换组和同名不同键。 |
| 校准竞争 | 校准用量 400，同步基线 1000。旧请求 980 迟到，下一有效值 1025，结果 425。重复提交同一快照仍为 425。 |
| 截断与调额 | 额度 100、已用 95、新增 20，结果 100。调高到 150 后再增 3 得 103。调低到 90 再升回 150 仍为 90。 |
| 周期与百分比 | 总额 80、已用 60，周期过半，剩余流量 25%、时间 50%，相差 25 个百分点。验证未取整比较、零值、临界值、换单位和无效输入。 |
| 日期与隔离 | 月重置日 31 在平年和闰年分别落到 2 月 28、29 日，3 月恢复 31 日。测试跨年、时区、夏令时、回拨及睡眠跨多期。仅 A 离线跨期时，A 重建基线并显示 `—`，B 的连续键仍应正常补差。 |
| 断流与恢复 | 覆盖订阅确认、行分片、超长帧、非法字段、CLI 缺失、超时、失败重试和旧进程迟到。仅监听退出仍能低频记账。累计失败保留上次读数和时间。 |
| 持久化 | 模拟进程中断、写入失败、文件截断、未来版本、连续启动和退出。恢复后用量与基线来自同一快照，旧配置可恢复，无双计、静默清空或残留子进程。 |
| 刷新与界面 | 纯直连或局域网下载不升频，代理越阈升频，低于阈值 14 秒不降、15 秒恢复。验证 0、1、3、超过 3 个套餐、长名称、重名、浅深色、三种样式、切换单位及首次空状态。 |
| 通知与开关 | 验证默认关闭、拒绝授权、同周期并发及重启去重、耗尽优先、下一周期恢复。待校准、采样失败或不可靠读数不触发额度提醒。 |

离线测试不能证明其他 Surge 版本、真实节点归属、签名权限或菜单栏体验。不要为通过测试放松校验或修改生产配置。
