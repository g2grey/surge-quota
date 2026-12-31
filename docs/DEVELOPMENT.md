# 架构、计量与测试

Surge Quota 用 Swift 6、SwiftPM、AppKit 和 SwiftUI 构建。应用从本机 Surge 读取末级代理节点的累计字节，按套餐归属计算增量。速率事件只决定下次采样时间。界面操作和默认值见[产品行为说明](PRD.md)，打包步骤见[自行构建](../README.md#自行构建)。

## 1. 模块与数据流

[Package.swift](../Package.swift) 定义四个模块。改动时可从下表找到对应实现和离线测试。

| 模块 | 职责 | 测试入口 |
| --- | --- | --- |
| [QuotaSurge](../Sources/QuotaSurge/) | 定位和调用 CLI，将累计计数、节点目录和速率事件转换为内存数据。在用户操作或单独授权的更新事件中核实来源、读取订阅。 | [CLI、来源识别和订阅响应](../Tests/QuotaSurgeTests/) |
| [QuotaCore](../Sources/QuotaCore/) | 计算归属、周期、用量、日均预算、提醒和刷新间隔。管理账本与状态文件。 | [计量、导入与恢复](../Tests/QuotaCoreTests/) |
| [QuotaPreferences](../Sources/QuotaPreferences/) | 编辑套餐、换算单位、预览配色和节点匹配、核对导入项。保存前的修改保留在草稿中。 | [输入、换算和草稿校验](../Tests/QuotaPreferencesTests/) |
| [SurgeQuota](../Sources/SurgeQuota/) | 协调采样、睡眠和唤醒，更新菜单栏、面板和设置，接入通知、登录启动及可选的版本检查。 | [集成、菜单栏和更新检查](../Tests/SurgeQuotaTests/) |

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
| `profile section get "Proxy Group"` | 仅在导入、核对已有套餐（包括合格的自动事件）或执行 `discover --json` 时检查当前配置的订阅来源。 |

自动校准另用 `--raw external-resource list`。导入与核对以 6.11.0 为最低接口版本，资源时间单独检查。优先唯一运行中的副本，未运行时再检查安装位置并按真实路径去重。未知版本由实际命令判断。工具不可执行、版本不足、进程未运行、超时和解析失败分开处理。

[SurgeClient](../Sources/QuotaSurge/SurgeClient.swift) 分开验证累计统计和速率事件。有效的空 `result` 允许建立空基线。无输出、结构缺失、超时或命令失败时保留上次成功的账本和采样时间。监听确认只表示已订阅事件，不能替代有效的速率帧。监听累计值、接口汇总、组汇总和速率积分都不用于记账。

### 从策略组到方向键

1. [策略组可复用其他组](https://manual.nssurge.com/policy-groups/policy-including.html)。展开时防止循环并排除直连等内建策略。没有策略组时也能使用统计中已观察到的独立代理。映射缓存有效期为 60 秒，遇到新键、显示名变化或主动要求重新核对时提前刷新。
2. [归属规则](../Sources/QuotaCore/Ledger.swift) 优先采纳手动指定的单个节点，再看组和前缀。同套餐重复命中合并，同一优先级下跨套餐冲突的节点排除并提示。不能解析的键、组汇总和无法区分的同名节点不计。Smart 切换按每个末级节点的实际增量分别计算。
3. 账本使用稳定的套餐 ID。节点和组由名称派生不透明标识。每个方向的基线使用完整计数键和可用的 `lineHash` 派生标识。名称相同也可能出现新键，不能据此拼接两段计数。
4. 保存归属变更时先取得新快照，按旧规则结算，再用同一快照为新规则建立基线。校准也同步保存本期用量与新基线。取样或提交失败时保留原配置。

### 按需导入订阅

- [本机扫描](../Sources/QuotaSurge/SourceScan.swift) 按独立的 `policy-path` 合并来源，核对名称前缀和末级成员。包含显式成员、引用其他组或包含全部代理的混合组不自动绑定。组绑定跟随成员变化。
- 「其他方式 → 粘贴订阅链接」使用遮蔽输入框。预览与读取共用 [SubscriptionLink](../Sources/QuotaCore/Import.swift) 校验 HTTPS 地址，拒绝含用户名、密码或转义主机名的链接。预览仅显示主机名，点「读取订阅」才会向该地址发起请求。
- [订阅读取](../Sources/QuotaSurge/SubscriptionTransport.swift) 只向用户选定的 HTTPS 地址发送 GET。临时会话禁用缓存、Cookie 和凭据复用，拒绝重定向。请求超时 8 秒，资源超时 12 秒，响应体上限 4 MiB。链接、配置和原始响应不进账本、CLI 参数或日志。
- [响应解析](../Sources/QuotaSurge/SubscriptionPayload.swift) 识别 Surge 代理列表，不跟随嵌套资源。`Subscription-Userinfo` 中正数 `total` 提供额度，`upload` 和 `download` 都有效时才相加并按总额封顶。首次导入忽略 `expire`。批量读取时各来源独立返回结果，缺失用量不填零。
- 粘贴地址与已知来源一致且至少一个成员可核实时才绑定组。只有名称可用时，单节点列表要求该节点命中，多节点列表要求至少两个本机匹配项。匹配项与已知来源重叠时拒绝推断。其余候选默认不勾选，需用户确认。
- 保存前重新采样并核对来源。按名称确认的节点、所属组和方向键映射必须与预览一致，累计数字允许增长。即使手动编辑能指定单个节点优先归属，导入也不能抢占已分配的节点。[批量导入](../Sources/QuotaCore/Import.swift) 对选中项共用一份快照，统一校验后一次提交。任一项失败时原账本不变。

### 已有套餐的读数

列表和详情的「校准…」与面板的「更多校准方式…」共用入口规则。仅按组匹配时默认在本机核对来源，首次查找失败转入手填。显式选择服务商核对时可原地重试。面板快速手填不查来源。用户确认当前主机并主动读取时，核对组集合、来源、前缀、成员、节点身份和实际归属。禁止混合手选或前缀规则。每次仅 GET 一个来源，要求返回的代理列表覆盖本地成员，三项字节数有效，额度完全相同。缺失或为零的 `expire` 不判断到期，过期、格式错误或重复字段拒绝校准。超额按耗尽预览。

网络等待不占编辑锁。响应后重新采样，在内存中跟踪确认前的有效增量。预览使用同一份本机样本估算差额，确认前重新检查来源与归属。任一中间样本回退、方向键不连续、切换周期或期间改过该套餐均拒绝旧结果。放弃时丢弃临时状态。

手动或服务商校准都在同一次账本提交内先按旧规则结算。仅当本期已有校准读数时，才用最终提交的已用字节减去结算后的已用字节。已标记漏计时注明与本机估算比较。预览和成功反馈共用 [Amount.difference](../Sources/QuotaCore/Amount.swift)，小于 1 GiB 或 1 GB 的差额分别用 MiB 或 MB，保留方向，只有精确相等才显示无差额。保存成功后才随本次快照返回反馈，不写入账本。

### 受限的文字候选

[TextExtractor](../Sources/QuotaSurge/TextExtractor.swift) 仅检查有效代理列表的节点名和说明行，按整行标签匹配简繁中文或英文。支持 MB、MiB、GB、GiB、TB、TiB。完整字节头优先，关键字段重复或无效时不拼接。候选保留数值、单位与舍入精度，按已知总额检查，要求用户明确填入。只有剩余量时先确认总额。自动路径只接受完整字节头。

### 订阅更新后的自动校准

- [ResourceEvents](../Sources/QuotaSurge/ResourceEvents.swift) 读取 Surge Mac 6.13.1 的顶层 `defines` 数组，按策略组的 `path` 匹配订阅。保留 `resources`、`result`、`list` 的数组和字典兼容路径。列表格式不兼容与订阅缺少有效更新时间分别提示，均不以当前时间替代。已授权套餐在后续本地检查中恢复。
- [AutomaticCoordinator](../Sources/SurgeQuota/AutomaticCoordinator.swift) 在常规采样成功后共享本机资源列表检查，通常间隔至少 60 秒。仅处理唯一远程策略组、就绪、无错误、未在更新且有非未来 Unix 秒时间的资源。启动、唤醒或失败后先等有效样本，实际编辑、快速校准或正在提交时避让。预检通过才读取组段，提交前重新核实事件与来源。资源时间失败不改变采样连接状态。
- [AutoGrant](../Sources/QuotaCore/AutoGrant.swift) 用完整 HTTPS 请求地址（去掉片段，保留转义及参数顺序）派生资源标识，再与排序后的组 ID 生成绑定标识。每次授权有独立随机标记。先写基准，后保存账本授权。原子文件 `auto-calibration.json` 由同一 Journal 串行管理，0600，按标记去重、按资源限频。缺失、损坏或标记不一致时不发送。关闭或改绑后残留文件不能授权。1.3.0 写回会移除授权，保留账本格式 1 和 2。
- [AdjustmentRules](../Sources/QuotaCore/AdjustmentRules.swift) 按套餐时区求周期，要求成功时间严格晚于起点加 3600 秒和最近校准，早于终点。早期事件与 24 小时限频内事件只推进已见时间。请求前持久化尝试时间，失败不重试。沿用单次 GET 的传输限制。限频跨重置、重启和开关往返。以实际尝试为起点，更新时刻与发现时刻都须相隔至少 86400 秒。仍获授权的来源保留最后一次尝试时间，避免其他套餐改变授权时放行迟发现的旧事件。未使用来源的过期记录在变更授权时清理。
- 在账本副本按样本时间结算到响应后的锚点，用 [UsageProgress](../Sources/SurgeQuota/Calibration.swift) 校验连续增量。串行提交时只更新目标账户，重新检查授权、版本、有效期、周期、计数及差额。双方均耗尽时不动，跨过耗尽状态需确认。忽略区为总额整除 100 与 10 MB 的较小值。仅可信正差在忽略区外、且不超过总额整除 100 时全额调高。滚动周期时用授权标记和上期已用量生成摘要，识别重复读数。自动调整使旧编辑令牌失效。待确认读数只在本次运行中保留。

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

[Cycle](../Sources/QuotaCore/Cycle.swift) 按套餐时区计算重置时刻。按月模式分别求相邻月份的边界。固定天数模式将基准日期和当地日期投影到公历日期上，按间隔向下取整计算相邻边界，支持未来基准。每条边界独立套用套餐时区和重置时刻，避免按固定秒数累加造成夏令时偏移。周期左闭右开，按真实秒数计算剩余比例。短月取月末，次月恢复原设日期。夏令时缺失的时刻取下一个有效时刻，重复时刻取第一次。

[重置调度](../Sources/SurgeQuota/ResetSchedule.swift) 保留各套餐的重置时刻。采样失败进入退避后，仍为尚未到期的套餐按时安排采样。唤醒时只排除睡眠中已经错过的时刻。

通常在重置后 3 秒内开始查询或取得跨期快照时匹配该时刻。如果重置前已经读到计数，但解析、保存等后续操作占用了采样时段，结束后立即补采。补采失败或进入睡眠就取消这次机会。账本逐套餐核对重置时刻，样本必须落在对应新周期的前 30 秒内。

- 有效边界样本为到期套餐建立新基线，已校准过的套餐从零开始新周期并重置提醒记录。跨越边界的差值无法可靠拆分，整段不计入新周期。
- 睡眠、离线或查询失败导致错过边界时，以恢复后的首个有效样本重建基线。受影响的套餐标记可能漏计，暂停展示余额和发送提醒，直到重新校准或下次采到有效重置边界。从未校准的套餐仍需用户确认初始用量。其他套餐独立结算。

### 读数与偏快阈值

[Meter](../Sources/QuotaCore/Meter.swift) 用展示时刻与周期终点间的实际秒数计算倒计时，取最大的完整天、小时或分钟。日均可用字节用 Decimal 计算为 `剩余字节 × 86400 ÷ 剩余秒数`，不足 24 小时直接显示余额。跨期未确认、待校准、耗尽或读数不可靠时隐藏预算。面板还会排除首次采样前、采样失败和未匹配的情况。悬停只读内存，不另启计时器。

[计量核心](../Sources/QuotaCore/Ledger.swift) 用 Decimal 交叉相乘，避免将 60% 与 50% 的差误判为不足 10 个百分点。设 T 为 `fastPercent`，可取 1～100，默认 10。令 D 为「剩余秒数 × 额度字节 − 周期秒数 × 剩余字节」，B 为「T × 额度字节 × 周期秒数」。

- `100 × D ≥ B` 判为偏快。界面按展示时刻判断，通知按采样时刻判断，仍要求同周期有可靠增量并刚越过阈值。
- 未达偏快但 `200 × D ≥ B` 时仅作温和配色提示。两侧格式化百分比相同时保持正常颜色。关闭通知不禁用阈值，关闭警示色不改变文字或通知。
- 异常和未知读数优先于耗尽和偏快。界面根据最近成功的归属结果逐套餐判断冲突和未匹配，冲突优先。未匹配不写入账本，也不改变 CLI v1 的异常枚举。

### 并发和保存

`Journal` 在账本副本上处理修改。已取消的查询或账本版本过期的结果不提交。编辑、跨期和产生提醒时立即保存，常规采样按 60 秒合并写入，睡眠和退出时尝试写回。写入失败会向界面报告错误。

[StateFile](../Sources/QuotaCore/StateFile.swift) 在 `~/Library/Application Support/Surge Quota/` 下使用 `.instance` 锁限制并发写入。目录和文件创建权限分别为 `0700` 和 `0600`。`state.json` 是带版本的明文文件，包含设置、用户确认的名称与匹配规则、本期用量、采样时间、不透明基线和提醒状态。写入同目录临时文件，完成同步后原子替换。加载时检查权限、格式和账本一致性，损坏或无法识别的文件不会被静默覆盖。

写入前按套餐核对编辑版本与草稿周期。降额按最新样本检查截断确认，其他套餐的有效边界样本在校准或导入时也按原规则结算。`Edit.order` 核对完整 ID 集合，`Edit.setPinned` 只修改最新套餐的置顶位。排序、置顶和普通采样不改变套餐编辑版本，已有 CLI 令牌仍受周期和有效期限制。

基础计量保留以下两个本期时间标记。另有自动核对时间、最近自动调整时间和调整量，跨期清除。

- `issueAt` 记录本次计数中断或错过重置的首次检测时间，异常类型变化时更新。持续异常不刷新时间，旧记录缺失时不补造。即时冲突、未匹配和采样失败没有独立时间。
- `lastCalibratedAt` 记录最近一次明确填写用量的导入或校准，包括零值和 CLI 校准。校准清除计量异常及其时间，仍存在的归属问题继续提示。跨期重建和修改本期范围时不沿用旧时间。

账本包含固定天数套餐时使用格式 2，避免旧版按月误算。所有套餐按月时仍为格式 1。读取时校验格式与规则一致，拒绝未知版本和无效日期。旧记录缺少异常原因时显示通用提示。缺失或无效的新配色、时间和偏好分别回退到系统默认、未知时间和默认选项，不放宽原有计量字段的校验。**升级和回退前请退出应用并备份整个数据目录。** 1.1.0 和 1.2.0 只能读取格式 1，写回可能丢弃新增字段。再次升级时，缺失的更新许可按关闭处理，独立缓存不能开启检查。

## 4. 刷新和系统集成

- [动态刷新](../Sources/QuotaCore/RefreshRate.swift) 空套餐不启动后台采样和监听。首次手动选择节点时按需查询。定时采集只合计已归属代理的上下行速率。空闲时目标间隔为 60 秒，达到 1,000,000 字节/秒时切为 5 秒，高速且面板展开时为 1 秒。连续低于阈值 15 秒后恢复低频。展开面板会请求刷新，常规查询不重叠。实际间隔受 CLI 耗时和失败重试影响。
- **子进程**　累计查询默认超时 8 秒，输出上限 16 MiB。最多一个监听进程，逐行解析，单帧上限 2 MiB，收到完整行后等待下一帧的时限为 60 秒。监听同时等待输出和取消管道，按剩余时限休眠。断流后退避重连，退出时仅回收自身子进程。标准输出在内存解析，标准错误丢弃。
- **系统集成**　应用使用 `NSStatusItem` 显示菜单栏。应用在用户启用提醒时申请[通知权限](https://developer.apple.com/documentation/usernotifications/asking-permission-to-use-notifications)，通过 [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice) 管理登录启动。提醒按套餐、周期和类型去重，同时越过多个阈值时只发送优先级最高的一条，并记录所有已触发类型。

### 界面与草稿

[窗口控制器](../Sources/SurgeQuota/Controller.swift)复用同一扇设置窗口。激活前切换为 regular，实际关闭后延迟恢复 accessory。关闭回调带独立标识，快速重开使旧回调失效。最小化与隐藏不释放编辑状态。最小内容尺寸固定为 640 × 540，避免长说明在最小提议宽度下撑高窗口。

[设置导航](../Sources/QuotaPreferences/SettingsNavigation.swift)按套餐 ID 区分列表、归属、手填、自动选择方式和明确核对。详情与自动校准状态页只观察快照。配置编辑、校准弹窗、导入及开启授权时才占用编辑会话。服务商预览与手填草稿分别报告，写入期间阻止关闭。撤权失败时按套餐暂停，重试独立于草稿。退出时合并提示，面板已明确放弃的快速输入和已确认的暂停风险不重复询问。

额度与可选新读数复用一次保存。若未获截断确认，账本通过错误返回本次结算的已用字节数，界面保留输入，重试时重新校验。错误携带的值不会作为成功采样发布。账本格式和命令行协议沿用 1.4.1。

[快捷菜单](../Sources/SurgeQuota/MenuController.swift)和面板复用[操作条件](../Sources/SurgeQuota/Interaction.swift)。右键或 Control 点按时保护已输入的快速校准，跳转按套餐 ID 定位，已有编辑会话优先。放弃草稿前先确认，保存期间拦截退出。设置窗口关闭时取消所属的导入和读取任务，旧会话回调不得影响新编辑。拖动排序只在松手后提交，写入失败时保留最近已保存的顺序。

[全局主题](../Sources/QuotaPreferences/ThemeSection.swift)按套餐 ID 保存三色主题的颜色序号，新增时优先分配使用次数较少的颜色。列表排序不会重新分配。单独配色优先于主题。批量清除在一次账本提交中完成，不改变归属、基线或读数。

[预览](../Sources/QuotaPreferences/AppearanceSection.swift)、面板和菜单栏共用 [Palette](../Sources/QuotaPreferences/Palette.swift)。自选色转换为不透明 sRGB，以六位十六进制保存。根据各自明暗外观的系统窗口背景计算对比度，文字低于 4.5∶1、条色低于 3∶1 时回退到系统色，保留原选择。菜单栏进度条可跟随面板，文字色始终独立。实际壁纸和半透明背景需目测。

### 版本检查

只有账本中的 `Options.checkUpdates` 能开启[更新检查](../Sources/SurgeQuota/UpdateChecker.swift)。默认关闭，不创建检查会话或定时任务。开启保存成功后才调度，关闭立即取消任务并清除提示。关闭写盘失败时本次运行仍暂停，在设置中提示重试。休眠和退出时取消检查，迟到的结果不再展示。

- **调度**　启用、启动、唤醒和展开面板时检查是否到期，最多保留一个到期任务。发请求前先保存尝试时间，失败也计入 24 小时间隔。手动检查可提前且与在途请求合并，实际请求重新计时。进程内用单调时钟等待，重启遇到未来的上次尝试时间时从当前时刻重新等待 24 小时。
- **请求**　[临时 HTTPS 会话](../Sources/SurgeQuota/UpdateTransport.swift)只请求 `GET https://api.github.com/repos/g2grey/surge-quota/releases/latest`，固定发送 `User-Agent: SurgeQuota`、`Accept: application/vnd.github+json` 和 `Accept-Encoding: identity`。禁用 Cookie、凭据存储和 URL 缓存，拒绝重定向。请求与资源超时分别为 8 秒和 12 秒，流式读取上限 256 KiB。不发送用量、配置、版本或令牌。
- **结果**　仅接受 HTTP 200、非草稿、非预发布且标签严格为 `vX.Y.Z` 的正式版。按三个无前导零的非负整数比较。下次展开面板时才提示，忽略只针对该版。仅在点击查看时用校验后的版本号拼出固定仓库的发行页地址，不使用响应内的链接或附件。
- **限流**　HTTP 429 或明确限流的 403 同时约束自动和手动请求。采用有效的 `Retry-After`，额度归零时与 `X-RateLimit-Reset` 取较晚者。无可用期限时等 60 秒，单次等待上限为 24 小时。
- **本地记录**　[UpdateStore](../Sources/SurgeQuota/UpdateStore.swift) 在账本同目录串行、原子写入 `update-check.json`，权限 `0600`，拒绝符号链接。仅存最近尝试时间、限流期限、忽略版本及已发现版本。关闭时清除已发现版本，保留其余记录。文件损坏或无法安全读写时暂停检查，不影响计量或账本版本。退出后可单独删除此文件清除检查记录。移除整个应用数据目录会一并删除账本，详见[隐私说明](../PRIVACY.md)。

### Agent CLI

Use the executable path copied from Settings → General as a single argument. No separate installation or PATH changes are needed. Each [command](../Sources/SurgeQuota/AgentCLI.swift) prints one JSON object with `version` (1) and `ok`. Success exits 0. Failure exits 1 with an `error` code.

**Read-only summaries** use separate field allowlists. Neither query contacts a provider, issues a calibration token or includes names, IDs, URLs, timestamps or raw diagnostic text.

```sh
"/Applications/Surge Quota.app/Contents/MacOS/SurgeQuota" discover --json
"/Applications/Surge Quota.app/Contents/MacOS/SurgeQuota" status --redacted --json
```

- `discover --json` uses the local Surge CLI to scan the active profile, even before the Surge Quota GUI has run. It never reads the ledger. Each entry in `sources` has `index`, `matchedNodes` and `canFetch`. A true flag only indicates a supported HTTPS address. Provider availability and usage remain unknown. An empty scan succeeds with an empty array. Failed discovery keeps v1 and `error: unavailable` and may add a fixed `reason` and, for `surgeVersionTooOld`, `requiredVersion: 6.11.0`. The installed version and raw errors are omitted.
- `status --redacted --json` returns `source`, `stale` and `summaries` for **all** saved plans. Each entry has `index`, `unit`, `quotaBytes`, `uncertain` and optional `usedBytes` and `remainingBytes`. The summary flags missing usage, metering warnings, live conflicts and unmatched live plans with `uncertain: true`.
- Both indexes start at 1 and apply only to the current import or plan list order. They are independent and cannot identify the same plan across queries.

The bilingual [assistant prompts](../Sources/QuotaPreferences/AgentGuide.swift) contain instructions only. At the default path above, each prompt includes one command for its task. Other paths get interface-only guidance. The prompt asks for separate, explicit consent before one query and directs the assistant back to the interface on refusal, failure or empty results. This is guidance for the assistant. It does not restrict a local process or prevent a third party from storing results. See [privacy](../PRIVACY.md#english).

**For both status commands, check `stale` first.** A live response (`source: "live"`) can be stale before the first successful sample or after a sampling failure. After the app quits, both commands can read a saved ledger (`source: "disk"`, `stale: true`) without issuing tokens. For each plan, check that the usage fields are present before interpreting `uncertain`. Missing usage is unknown. An explicit zero is valid.

**Full status and calibration** are separate from the assistant prompts. Keep full output private.

- `status --json` returns `source`, `stale` and `plans`. Entries contain `id` (UUID), `name`, `unit`, `quotaBytes`, `resetAt`, `uncertain` and optional `usedBytes`, `remainingBytes`, `sampledAt`, `reason` and `token`. Times are ISO 8601. Here `uncertain` covers metering warnings and conflicts. It can be false even when usage is missing or no proxies match.
- With the GUI running and local writes enabled, choose a plan by UUID and have its token ready. Run `calibrate <UUID> --used <decimal> --unit GiB` or substitute `--remaining` and/or `GB`. Immediately pipe the token as one line to stdin. The CLI rejects interactive terminals and allows **2 seconds** to read the line. Never log the token or pass it in argv. Append `--confirm-zero` only for an intentional zero used amount. This sets an absolute reading at a fresh local sample.
- Tokens are in-memory concurrency checks, valid for at most 120 seconds. They can expire earlier on eviction, edits, reset, disabling writes, sleep or restart. Any process with the same user ID can query and, if enabled, calibrate. No subscription fetches or direct file writes are available.
- On failure, exit 1 and inspect `error`. For `busy`, `stale` or `outcomeUnknown`, query again and verify the latest state before deciding whether to proceed. Never blindly retry a write. If the running app cannot answer, the CLI fails without using an old disk snapshot.

## 5. 开发验证

项目使用 Swift Package Manager，无第三方包依赖。在 macOS 上使用带 Swift 6 和 macOS SDK 的 Xcode 工具链。从仓库根目录运行测试和 Release 构建，涉及并发、采集或状态恢复时追加线程检查。

```sh
swift test
swift test --parallel
swift build -c release
swift test --sanitize=thread
```

离线测试无需运行 Surge 或访问服务商、GitHub。修复缺陷时先用合成数据复现，再验证修复和失败后的恢复路径。可参考[导入用例](../Tests/QuotaSurgeTests/ImportDiscoveryTests.swift)中的替身进程、[更新调度](../Tests/SurgeQuotaTests/UpdateCheckerTests.swift)中的可控时钟和[请求用例](../Tests/SurgeQuotaTests/UpdateTransportTests.swift)中的模拟响应。账本测试使用独立临时目录。

本地已有 `v1.3.0` 标签时，从项目根目录运行 `bash Tests/Rollback/check.sh` 可执行[账本回退验证](../Tests/Rollback/check.sh)。脚本在临时目录分别编译旧版和当前计量核心，用两种重置规则生成合成账本，升级后启用自动校准，再由旧版写回。重新升级时核对授权失效、用量增量、提醒去重和配色。脚本不会获取远端内容或启动应用。

运行应用需要 Surge Mac。按[打包脚本](../scripts/package.sh)的要求传入尚不存在的绝对输出路径。脚本生成临时签名的应用 ZIP 和校验文件，不会安装或启动应用。**更换解压目录无法隔离账本。** 请用独立的 macOS 测试账户和虚构数据试运行。不要为复现问题切换策略、重启 Surge、刷新订阅、清空统计或制造真实下载流量。

以下回归检查包含离线算例及需要在应用包中核对的界面行为。字节算例的额度除特别注明外均大于测试用量。实际验证范围以对应版本说明为准。

| 场景 | 输入与预期 |
| --- | --- |
| 首次校准 | 结构有效的空集合允许以用户填写的 40 字节和空基线开始。无输出、字段缺失或命令失败均不能接受校准。首次出现的新键不得把历史值记到 40 上。 |
| 订阅导入 | 合成配置覆盖相同链接多组、前缀、过滤、混合组、过期订阅、超额、切换配置、重复导入及回滚。用替身 CLI 和网络响应验证两种入口的归属与基线一致，默认无联网，敏感数据不进账本。 |
| Agent 辅助 | 核对中英文提示词、非标准路径和单条命令限制。用替身检查同源合并和零订阅请求。核对摘要字段白名单、零与未知、写入开关开启、磁盘过期与运行中断连，拒绝将完整查询结果转发为摘要。 |
| 解析与去重 | 带方括号的同一节点同时出现在两组。入站 100→130、出站 40→45，总共增加 35 字节。直连、未知键和跨套餐冲突贡献 0。 |
| 换节点与回退 | 一键 80→2，另一键 20→27。只增加 7，回退键以 2 重建。补测新键、消失再出现、改名、换组和同名不同键。 |
| 校准竞争 | 校准用量 400，同步基线 1000。旧请求 980 迟到，下一有效值 1025，结果 425。重复提交同一快照仍为 425。 |
| 截断与调额 | 额度 100、已用 95、新增 20，结果 100。调高到 150 后再增 3 得 103。调低到 90 再升回 150 仍为 90。 |
| 周期与百分比 | 总额 80、已用 60，周期过半，剩余流量 25%、时间 50%，相差 25 个百分点。验证未取整比较、零值、临界值、换单位和无效输入。 |
| 日期与隔离 | 固定周期测试未来基准、闰日、夏令时、混合账本重开与回退保护。月重置日 31 在平年和闰年分别落到 2 月 28、29 日，3 月恢复 31 日。测试跨年、时区、夏令时、回拨及睡眠跨多期。仅 A 离线跨期时，A 重建基线并显示 `—`，B 的连续键仍应正常补差。 |
| 断流与恢复 | 覆盖订阅确认、行分片、超长帧、非法字段、CLI 缺失、超时、失败重试和旧进程迟到。仅监听退出仍能低频记账。累计失败保留上次读数和时间。 |
| 持久化 | 模拟进程中断、写入失败、文件截断、未来版本、连续启动和退出。恢复后用量与基线来自同一快照，旧配置可恢复，无双计、静默清空或残留子进程。 |
| 刷新与界面 | 纯直连或局域网下载不升频，代理越阈升频，低于阈值 14 秒不降、15 秒恢复。验证 0、1、3、超过 3 个套餐、长名称、重名、浅深色、三种样式、切换单位及首次空状态。 |
| 通知与开关 | 验证默认关闭、拒绝授权、同周期并发及重启去重、耗尽优先、下一周期恢复。待校准、采样失败或不可靠读数不触发额度提醒。 |
| 时间与阈值 | 60 GiB 剩 10 天为日均 6 GiB。测试正好和不足 24 小时、60 秒、跨夏令时及重置后。阈值 10 时覆盖 4.99、5、9.99 和 10 个百分点，阈值 1 时覆盖两侧同显 50% 或 `<1%`。 |
| 反馈与兼容 | 已用 20 MB、保存时自然增长 2 MB，校准为 35 MB，差额为 +13 MB。验证持续异常、首次校准、清零、写入失败。用 1.1.0 读写新版合成账本再升级，核对周期、用量、基线、提醒去重及 CLI 写入开关。 |
| 交互 | 高频采样期间试拖动排序、切换配色及取消编辑。核对四项置顶、排序回滚、有效令牌、右键与快速输入、退出确认、VoiceOver 和明暗外观回退。 |
| 版本检查 | 关闭时零请求。模拟开关往返、重启、休眠、回拨、手动检查、限流、忽略、超限响应、错误标签和缓存损坏。验证在途结果不挪动已展开的面板，后台检查不改账本版本。 |

离线测试不能证明其他 Surge 版本、真实节点归属、签名权限或菜单栏体验。不要为通过测试放松校验或修改生产配置。
