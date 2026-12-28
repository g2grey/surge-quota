import SwiftUI
import QuotaCore

@MainActor
final class EditorSession {
    var cancelImport: (@MainActor () -> Task<Void, Never>?)?
    var cancelProvider: (@MainActor () -> Task<Void, Never>?)?
}

extension View {
    func discardChanges(_ presented: Binding<Bool>, onDiscard: @escaping () -> Void) -> some View {
        alert(tr("放弃未保存的更改？", "Discard unsaved changes?"), isPresented: presented) {
            Button(tr("继续编辑", "Keep Editing"), role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button(tr("放弃更改", "Discard Changes"), role: .destructive, action: onDiscard)
        }
    }
}

@MainActor
public final class PreferencesModel: ObservableObject {
    public let bridge = PreferencesBridge()
    @Published private(set) var editor: EditorSession?
    public var isEditing: Bool { editor != nil }
    @Published public var agentUnavailable = false
    @Published var quickDraft: QuickDraft?
    @Published public var quickError: String?
    public var editVersions: [UUID: Int] = [:]
    @Published public var plans: [Plan] = []
    @Published public var nodes: [Node] = []
    @Published public var usage: [UUID: Int64] = [:]
    @Published public var options = Options()
    @Published public var notificationStatus = ""
    @Published public var loginStatus = ""
    @Published public var connection = ""

    public var onSave: @MainActor (Plan, Int64?, EditStamp?, Bool) async throws -> Void = { _, _, _, _ in throw CancellationError() }
    public var onRemove: @MainActor (UUID) async throws -> Void = { _ in throw CancellationError() }
    public var onOrder: @MainActor ([UUID]) async throws -> Void = { _ in throw CancellationError() }
    public var onClearAppearances: @MainActor () async throws -> Void = { throw CancellationError() }
    public var onOptions: @MainActor (Options) async throws -> Void = { _ in throw CancellationError() }
    public var onInteraction: @MainActor () -> Void = {}
    public var onCheckInstallation: @MainActor () -> Void = {}
    public var diagnostic: (Error) -> String? = { _ in nil }
    public var onRetry: @MainActor () -> Void = {}
    public var onDiscover: @MainActor () async throws -> [ImportCandidate] = { throw CancellationError() }
    public var onReadUsage: @MainActor (Set<String>) async throws -> [ImportCandidate] = { _ in throw CancellationError() }
    public var onReadLink: @MainActor (String) async throws -> [ImportCandidate] = { _ in throw CancellationError() }
    public var onImport: @MainActor ([ImportSelection]) async throws -> Void = { _ in throw CancellationError() }
    public var cancelImport: (@MainActor () -> Task<Void, Never>?)? { editor?.cancelImport }
    public var onProviderHost: @MainActor (UUID, EditStamp) async throws -> String = { _, _ in throw CancellationError() }
    public var onProviderRead: @MainActor (UUID) async throws -> ProviderPreview = { _ in throw CancellationError() }
    public var onProviderApply: @MainActor (UUID) async throws -> Void = { _ in throw CancellationError() }
    public var onProviderClear: @MainActor () -> Void = {}
    public var cancelProvider: (@MainActor () -> Task<Void, Never>?)? { editor?.cancelProvider }

    public init() {}

    // Own the edit from selection until explicit completion or window close.
    // SwiftUI can deliver disappearance after another window has already opened.
    func openEditor() -> EditorSession? {
        guard !isEditing, quick == nil, !bridge.busy, !bridge.confirming else { return nil }
        let session = EditorSession()
        if bridge.feedback != nil { bridge.feedback = nil }
        onInteraction()
        editor = session
        return session
    }

    func report(_ session: EditorSession, dirty: Bool? = nil, busy: Bool? = nil, confirming: Bool? = nil) {
        guard editor === session else { return }
        if let dirty, dirty != bridge.dirty { bridge.dirty = dirty }
        if let busy, busy != bridge.busy { bridge.busy = busy }
        if let confirming, confirming != bridge.confirming { bridge.confirming = confirming }
    }

    func closeEditor(_ session: EditorSession) {
        guard editor === session else { return }
        let importing = session.cancelImport
        let checking = session.cancelProvider
        session.cancelImport = nil
        session.cancelProvider = nil
        _ = importing?()
        _ = checking?()
        report(session, dirty: false, busy: false, confirming: false)
        editor = nil
    }

    public func closeEditor() {
        if let editor { closeEditor(editor) }
    }

    func stamp(_ plan: Plan) -> EditStamp {
        EditStamp(plan: plan, version: editVersions[plan.id, default: 0], now: Date())
    }
}

private enum Selection {
    case plan(Plan, EditStamp?, PlanEditor.Page)
    case importing(ImportMethod)
}

enum PinState {
    case shown, overflow, automatic, hidden

    init(_ plan: Plan, in plans: [Plan]) {
        let visible = QuotaText.visible(plans).contains { $0.id == plan.id }
        self = plan.pinned ? (visible ? .shown : .overflow) : (visible ? .automatic : .hidden)
    }

    var description: String {
        switch self {
        case .shown: tr("已置顶，在菜单栏显示", "Pinned and visible in the menu bar")
        case .overflow: tr("已置顶，超出前三项", "Pinned, outside the first three")
        case .automatic: tr("未置顶，默认显示", "Unpinned, visible by default")
        case .hidden: tr("未置顶", "Unpinned")
        }
    }
}

struct PlanOrder {
    let ids: [UUID]

    func moving(_ source: IndexSet, to destination: Int, current: [UUID]) -> [UUID]? {
        guard ids == current, !source.isEmpty, source.allSatisfy(ids.indices.contains),
              (0...ids.count).contains(destination) else { return nil }
        var next = ids
        next.move(fromOffsets: source, toOffset: destination)
        return next == ids ? nil : next
    }
}

public struct PreferencesView: View {
    @ObservedObject private var model: PreferencesModel
    @ObservedObject private var bridge: PreferencesBridge
    @State private var route: (session: EditorSession, selection: Selection)?
    @State private var removing: Plan?
    enum Page { case plans, appearance, general }
    @Environment(\.colorScheme) private var scheme
    @State private var page: Page = .plans
    @State private var clearingColors = false
    @State private var error: String?
    @State private var updateError: String?
    @State private var listID = UUID()
    @State private var copied = false

    public init(model: PreferencesModel, editID: UUID? = nil, add: Bool = false, matching: Bool = false) {
        self.model = model
        self.bridge = model.bridge
        let target = model.plans.first { $0.id == editID }
        if (target != nil || add), let session = model.openEditor() {
            let page: PlanEditor.Page = target == nil ? .details : matching ? .matching : .usage
            _route = State(initialValue: (session, .plan(target ?? Plan(), target.map(model.stamp), page)))
        }
    }

    private func open(_ selection: Selection) {
        if let session = model.openEditor() { route = (session, selection) }
    }

    private func finish(_ session: EditorSession) {
        guard route?.session === session else { return }
        model.closeEditor(session)
        route = nil
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let hint = bridge.hint {
                Text(hint).font(.callout).foregroundStyle(.orange).padding(.top, 8)
            }
            if let route {
                switch route.selection {
                case .importing(let method):
                    ImportView(model: model, session: route.session, method: method) { finish(route.session) }
                        .id(ObjectIdentifier(route.session))
                case let .plan(plan, stamp, page):
                    PlanEditor(model: model, session: route.session, plan: plan, stamp: stamp,
                               page: page) { finish(route.session) }
                        .id(ObjectIdentifier(route.session))
                }
            } else {
                overview
            }
        }
        .frame(minWidth: 610, minHeight: 490)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var overview: some View {
        VStack(spacing: 0) {
            Picker(tr("设置", "Settings"), selection: $page) {
                Label(tr("套餐", "Plans"), systemImage: "square.stack.3d.up").tag(Page.plans)
                Label(tr("外观", "Appearance"), systemImage: "paintpalette").tag(Page.appearance)
                Label(tr("通用", "General"), systemImage: "slider.horizontal.3").tag(Page.general)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 360)
            .padding(.vertical, 14)
            Divider()
            switch page {
            case .general: general
            case .appearance: appearance
            case .plans:
                planList
                Divider()
                AgentGuideRow(guide: .add).padding(.horizontal, 20).padding(.vertical, 12)
            }
            Divider()
            ConnectionBar(model: model, busy: bridge.busy)
        }
        .disabled(bridge.busy || model.quick != nil)
        .onChange(of: removing != nil || error != nil || clearingColors) { _, confirming in
            if !model.isEditing { bridge.confirming = confirming }
        }
        .alert(tr("所有套餐跟随全局配色？", "Use global colors for all plans?"), isPresented: $clearingColors) {
            Button(tr("取消", "Cancel"), role: .cancel) {}
            Button(tr("清除单独配色", "Clear overrides"), role: .destructive) {
                perform { try await model.onClearAppearances() }
            }
        } message: {
            Text(tr("将清除所有套餐的单独配色，保留全局主题、用量和重置规则。",
                    "This clears individual color choices. Your global theme, usage and reset rules stay the same."))
        }
        .alert(tr("删除套餐？", "Delete plan?"), isPresented: presented($removing), presenting: removing) { plan in
            Button(tr("取消", "Cancel"), role: .cancel) {}
            Button(tr("删除", "Delete"), role: .destructive) {
                perform { try await model.onRemove(plan.id) }
            }
        } message: { plan in
            Text(tr("将删除「\(plan.name)」的本地配置与本期用量，不会更改 Surge。",
                    "Delete local settings and usage for “\(plan.name)”? Surge will not change."))
        }
        .alert(tr("更改未生效", "Changes not applied"), isPresented: presented($error)) {
            Button(tr("好", "OK")) {}
        } message: { Text(error ?? "") }
    }

    @ViewBuilder
    private var planList: some View {
        if model.plans.isEmpty {
            ContentUnavailableView {
                Label(tr("添加第一个套餐", "Add your first plan"), systemImage: "chart.bar.xaxis")
            } description: {
                Text(tr("从当前配置自动识别套餐，确认后再保存。也可以手动添加。",
                        "Find plans in the active profile and review them before saving."))
            } actions: {
                addButtons
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            plans
        }
    }

    private var addButtons: some View {
        HStack(spacing: 10) {
            Button { open(.importing(.local)) } label: {
                Label(tr("从 Surge 导入", "Import from Surge"), systemImage: "square.and.arrow.down")
            }.buttonStyle(.borderedProminent)
            .help(tr("在本机识别当前配置中的独立订阅，不访问服务商。", "Find independent sources in the active profile locally, without contacting providers."))
            Button { open(.plan(Plan(), nil, .details)) } label: {
                Label(tr("手动添加", "Add Manually"), systemImage: "plus")
            }
            .keyboardShortcut("n", modifiers: .command)
            .help(tr("自行填写额度，按策略组、名称前缀或单个节点分配流量。", "Enter an allowance and assign traffic by group, prefix or individual proxy."))
            Menu(tr("其他方式", "More")) {
                Button(tr("粘贴订阅链接…", "Paste Subscription Link…")) { open(.importing(.link)) }
            }
            .fixedSize()
            .help(tr("仅在无法直接导入时考虑粘贴链接。链接可能含凭据，优先从 Surge 导入或手动添加。",
                     "Links may contain credentials. Prefer importing from Surge or adding manually."))
        }
        .fixedSize()
    }

    private var plans: some View {
        let order = PlanOrder(ids: model.plans.map(\.id))
        return VStack(spacing: 0) {
            HStack {
                Text(model.plans.contains(where: \.pinned)
                     ? tr("菜单栏显示前三个置顶套餐", "First three pins appear in the bar")
                     : tr("未置顶时默认显示前三个套餐", "No pins. Showing the first three plans."))
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer()
                addButtons
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            List {
                ForEach(model.plans) { plan in
                    planRow(plan, order: order)
                }
                .onMove { source, destination in
                    reorder(order, source: source, to: destination)
                }
                .moveDisabled(bridge.busy || model.quick != nil)
            }
            .listStyle(.inset)
            .id(listID)
        }
    }

    private func planRow(_ plan: Plan, order: PlanOrder) -> some View {
        let used = model.usage[plan.id]
        let index = order.ids.firstIndex(of: plan.id) ?? 0
        let pin = PinState(plan, in: model.plans)
        let action = plan.pinned ? tr("取消置顶", "Unpin") : tr("置顶到菜单栏", "Pin to menu bar")
        return HStack(spacing: 12) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                .help(tr("拖动排序", "Drag to reorder")).accessibilityHidden(true)
            Button {
                perform { try await bridge.onPin(plan.id, !plan.pinned) }
            } label: {
                Image(systemName: plan.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(pin == .shown ? Color.accentColor : Color.secondary)
                    .frame(width: 20, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(pin.description + " · " + action)
            .accessibilityLabel(action).accessibilityValue(pin.description)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Button { editColors(plan) } label: {
                        colorDot(plan).frame(width: 18, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("编辑配色", "Edit colors"))
                    .help(tr("单独调整此套餐的流量条和菜单栏颜色。", "Change this plan’s panel and menu bar colors."))
                    Text(plan.name).font(.headline).lineLimit(1).help(plan.name)
                    if pin == .overflow || pin == .automatic {
                        Text(pin.description).font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                }
                if let feedback = bridge.feedback, feedback.planID == plan.id, error == nil {
                    Text(feedback.message).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    let value = used.map { tr("已用 ", "Used ") + Amount.display($0, in: plan.unit) } ?? tr("待校准", "Not calibrated")
                    Text("\(value) / \(Amount.display(plan.quota, in: plan.unit))")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 8) {
                Button { reorder(order, source: IndexSet(integer: index), to: index - 1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0).help(tr("上移", "Move up")).accessibilityLabel(tr("上移", "Move up"))
                Button { reorder(order, source: IndexSet(integer: index), to: index + 2) } label: { Image(systemName: "chevron.down") }
                    .disabled(index + 1 >= model.plans.count).help(tr("下移", "Move down")).accessibilityLabel(tr("下移", "Move down"))
            }
            .buttonStyle(.borderless)
            Button(tr("校准", "Calibrate")) { open(.plan(plan, model.stamp(plan), .usage)) }
                .buttonStyle(.bordered)
                .help(tr("输入服务商本期读数或核对已绑定来源，不清空 Surge 统计。", "Enter this cycle’s reading or check a linked source. Surge counters stay intact."))
            Button(tr("编辑", "Edit")) { open(.plan(plan, model.stamp(plan), .details)) }
                .buttonStyle(.bordered)
                .help(tr("修改额度、周期、节点归属或单独配色。", "Edit allowance, reset schedule, matching or colors."))
            Menu {
                Button(tr("删除套餐…", "Delete Plan…"), role: .destructive) { removing = plan }
            } label: {
                Label(tr("更多操作", "More actions"), systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.vertical, 8)
        .contextMenu {
            Button(tr("删除套餐…", "Delete Plan…"), role: .destructive) { removing = plan }
        }
    }

    private func reorder(_ order: PlanOrder, source: IndexSet, to destination: Int) {
        guard let ids = order.moving(source, to: destination, current: model.plans.map(\.id)),
              !bridge.busy, model.quick == nil, !model.isEditing else {
            listID = UUID()
            return
        }
        perform {
            do { try await model.onOrder(ids) }
            catch { listID = UUID(); throw error }
        }
    }

    private func presented<T>(_ binding: Binding<T?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil }, set: { if !$0 { binding.wrappedValue = nil } })
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !bridge.busy, !model.isEditing, model.quick == nil else { return }
        bridge.busy = true
        if bridge.feedback != nil { bridge.feedback = nil }
        Task {
            defer { bridge.busy = false }
            do { try await operation() } catch { self.error = error.localizedDescription }
        }
    }

    private func option<T>(_ path: WritableKeyPath<Options, T>) -> Binding<T> {
        Binding(get: { model.options[keyPath: path] }, set: { value in
            var changed = model.options
            changed[keyPath: path] = value
            perform { try await model.onOptions(changed) }
        })
    }

    private func editColors(_ plan: Plan) {
        open(.plan(plan, model.stamp(plan), .colors))
    }

    private func colorDot(_ plan: Plan) -> some View {
        Circle().fill(Color(nsColor: Palette.bar(plan, menu: false, dark: scheme == .dark, options: model.options)))
            .frame(width: 12, height: 12)
    }

    private var appearance: some View {
        Form {
            ThemeSection(options: model.options, bridge: bridge) { next in
                perform { try await model.onOptions(next) }
            }
            if !model.plans.isEmpty {
                Section {
                    ForEach(model.plans) { plan in
                        Button {
                            editColors(plan)
                        } label: {
                            HStack {
                                colorDot(plan)
                                Text(plan.name).lineLimit(1)
                                Spacer()
                                Text(plan.appearance == nil ? tr("跟随全局", "Global") : tr("单独配色", "Custom"))
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(tr("单独配色会保留，切换主题不会覆盖它。", "Individual colors stay in place when you change themes."))
                    }
                } header: {
                    HStack {
                        Text(tr("套餐配色", "Plan colors"))
                        Spacer()
                        Button(tr("全部跟随全局", "Use global for all")) { clearingColors = true }
                            .disabled(!model.plans.contains { $0.appearance != nil })
                            .help(tr("确认后清除所有套餐的单独配色。", "Clear individual color choices after confirmation."))
                    }
                }
            }
            Section(tr("菜单栏", "Menu bar")) {
                Picker(tr("显示样式", "Style"), selection: option(\.style)) {
                    Text(tr("进度条", "Progress")).tag(QuotaCore.MenuStyle.progress)
                    Text(tr("首字母", "Initials")).tag(QuotaCore.MenuStyle.initials)
                    Text(tr("双行", "Two lines")).tag(QuotaCore.MenuStyle.stacked)
                }
                .pickerStyle(.segmented)
                .help(tr("进度条可对照剩余时间。首字母适合空间有限时使用。", "Progress compares quota with time left. Initials save space."))
                Toggle(tr("消耗偏快时使用警示色", "Use warning colors when ahead of pace"), isOn: option(\.warningColors))
                    .help(tr("仅改变流量条颜色，不影响状态文字、通知或计量。", "Only changes bar colors, leaving status text, alerts and metering intact."))
                Stepper(value: option(\.reminders.fastPercent), in: 1...100) {
                    HStack {
                        Text(tr("消耗偏快阈值（界面和通知共用）", "High usage threshold (display and alerts)"))
                        Spacer()
                        Text("\(model.options.reminders.fastPercent)" + tr(" 个百分点", " pp")).monospacedDigit()
                    }
                }
                .help(tr("剩余流量比剩余时间落后多少个百分点时提示消耗偏快。", "How far quota can trail time left, in percentage points, before a high usage warning."))
                Text(tr("彩条表示剩余流量，竖线表示剩余时间。流量落后达到阈值时标记消耗偏快。开启警示色后，从一半阈值起提醒。",
                        "The bar shows quota left and the marker shows time left. When the gap reaches the threshold, usage is marked ahead of pace. Warning colors start at half the threshold."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }

    private var general: some View {
        Form {
            Section(tr("启动", "Startup")) {
                Toggle(tr("登录时启动", "Open at login"), isOn: option(\.login))
                    .help(tr("登录 Mac 后自动打开 Surge Quota，不会启动或修改 Surge。", "Open Surge Quota when you sign in. This does not start or change Surge."))
                if !model.loginStatus.isEmpty { Text(model.loginStatus).font(.caption).foregroundStyle(.secondary) }
            }
            Section(tr("提醒", "Alerts")) {
                Toggle(tr("允许通知", "Enable notifications"), isOn: option(\.reminders.enabled))
                    .help(tr("启用时可能请求系统通知权限。关闭后仍显示用量状态。", "May request notification permission. Status remains visible when alerts are off."))
                if !model.notificationStatus.isEmpty {
                    Text(model.notificationStatus).font(.caption).foregroundStyle(.secondary)
                }
                Group {
                    Toggle(tr("额度耗尽", "Allowance exhausted"), isOn: option(\.reminders.empty))
                        .help(tr("余额为零时提醒，每个套餐每期最多一次。", "Notify once per cycle when a plan runs out."))
                    reminder(tr("低余额", "Low balance"), \.reminders.low, \.reminders.lowPercent, "%")
                    Toggle(tr("消耗偏快", "High usage"), isOn: option(\.reminders.fast))
                        .help(tr("使用「外观」中的消耗偏快阈值，不受警示色开关影响。", "Uses the threshold in Appearance, even with warning colors off."))
                    Text(tr("剩余流量降至所选比例或比剩余时间落后所选百分点时提醒。每个套餐、每类提醒每周期最多一次。",
                            "Alert when quota left drops to the selected percentage or trails time left by the selected points. Once per type, plan and cycle."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                .disabled(!model.options.reminders.enabled)
            }
            updates
            Section(tr("Agent 命令行", "Agent CLI")) {
                Toggle(tr("允许本机命令行写入", "Allow local CLI writes"), isOn: option(\.cliWrite))
                    .help(tr("同一用户下的程序均可校准用量。复制指引或查询时无需开启。", "Allows any app under this account to calibrate usage. Not needed to copy prompts or read summaries."))
                Text(tr("同一 macOS 用户下的程序可查询用量。开启后，这些程序也可校准用量。",
                        "Apps running as this macOS user can read usage. Enable writes to let them calibrate it too."))
                    .font(.callout).foregroundStyle(.secondary)
                if let path = Bundle.main.executablePath {
                    Button(copied ? tr("已复制路径", "Path copied") : tr("复制调用路径", "Copy executable path")) {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(path, forType: .string)
                    }
                    .help(path)
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(2))
                        copied = false
                    }
                    if path.contains("/AppTranslocation/") {
                        Text(tr("当前路径是临时路径。请先将应用移至「应用程序」并重新打开。",
                                "This path is temporary. Move the app to Applications and reopen it first."))
                            .font(.callout).foregroundStyle(.orange)
                    }
                }
                if model.agentUnavailable {
                    Text(tr("本机命令行暂不可用，菜单栏计量不受影响。",
                            "The local CLI is unavailable. Menu bar metering is unaffected."))
                        .font(.callout).foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var updates: some View {
        let enabled = model.options.checkUpdates && !bridge.updatePaused
        return Section(tr("版本更新", "Updates")) {
            if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
               let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                LabeledContent(tr("当前版本", "Current version"), value: "Surge Quota \(version) (\(build))")
            }
            Toggle(tr("允许检查更新", "Allow update checks"), isOn: Binding(
                get: { enabled },
                set: saveUpdatePermission
            ))
            .help(tr("关闭后停止自动和手动更新检查。不会自动下载或安装。", "Turn off to stop all update checks. No automatic downloads or installs."))
            Text(tr("开启后，每 24 小时最多自动检查一次 GitHub 公开仓库。GitHub 可见出口 IP。不会自动下载或安装。",
                    "When enabled, the app checks the public repository at most once every 24 hours. GitHub sees your public IP. Nothing is downloaded or installed automatically."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if bridge.updatePaused {
                HStack {
                    Text(tr("本次运行已暂停检查，关闭偏好未保存。重启后可能恢复检查。",
                            "Checks are paused. The change was not saved and checks may resume after restarting."))
                        .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(tr("重试关闭", "Retry disabling")) { saveUpdatePermission(false) }
                }
            }
            if let updateError {
                Text(updateError).font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Button(tr("立即检查", "Check now")) {
                    guard model.options.checkUpdates, !bridge.updatePaused, !bridge.checking else { return }
                    bridge.onCheck()
                }.disabled(!enabled || bridge.checking)
                .help(tr("向 GitHub 查询最新稳定版，可能受检查间隔限制。", "Ask GitHub for the latest stable release, subject to rate limits."))
                if !enabled {
                    Text(tr("不会连接 GitHub 检查更新", "No connections to GitHub for update checks"))
                        .font(.callout).foregroundStyle(.secondary)
                } else if bridge.checking {
                    ProgressView().controlSize(.small)
                    Text(tr("正在检查…", "Checking…")).font(.callout).foregroundStyle(.secondary)
                } else {
                    if let message = bridge.updateMessage {
                        Text(message).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let version = bridge.manualVersion {
                        Button(tr("查看 \(version) ↗", "View \(version) ↗")) { bridge.onViewUpdate(version) }
                            .buttonStyle(.link).fixedSize()
                    }
                }
            }
        }
    }

    private func saveUpdatePermission(_ enabled: Bool) {
        perform {
            updateError = nil
            do { try await bridge.onUpdateToggle(enabled) }
            catch {
                if enabled {
                    updateError = tr("设置未保存，未开启更新检查。请重试。",
                                     "The setting was not saved. Checks remain off. Try again.")
                } else if !bridge.updatePaused {
                    updateError = tr("未能关闭更新检查，请重试。", "Could not turn off update checks. Try again.")
                }
            }
        }
    }

    private func reminder(_ label: String, _ enabled: WritableKeyPath<Options, Bool>,
                          _ amount: WritableKeyPath<Options, Int>, _ suffix: String) -> some View {
        HStack {
            Toggle(label, isOn: option(enabled)).toggleStyle(.checkbox)
            Spacer()
            Text("\(model.options[keyPath: amount])\(suffix)").monospacedDigit()
            Stepper(label, value: option(amount), in: 1...100)
                .labelsHidden().disabled(!model.options[keyPath: enabled])
        }
        .help(tr("当余额降至所选比例时通知，每个套餐每期最多一次。", "Notify once per plan per cycle when balance reaches this percentage."))
    }
}

struct ConnectionBar: View {
    @State private var showingHelp = false
    @ObservedObject var model: PreferencesModel
    var busy: Bool
    var choosingNodes = false
    private var installationOnly: Bool { model.plans.isEmpty && !choosingNodes }

    var body: some View {
        HStack(spacing: 8) {
            if busy { ProgressView().controlSize(.small) }
            else { Image(systemName: "waveform.path.ecg") }
            Text(model.connection.isEmpty ? tr("正在检查连接…", "Checking connection…") : model.connection)
                .lineLimit(2).help(model.connection)
            Spacer()
            Button(tr("查看帮助", "Help")) { showingHelp.toggle() }
                .popover(isPresented: $showingHelp) {
                    Text(tr("请只打开一个 Surge Mac 副本。导入需要 6.11.0 或更高版本，使用应用内置工具，无需安装 Skill 或设置 PATH。",
                            "Open one copy of Surge Mac. Import needs 6.11.0 or later and uses its bundled CLI. No skill or PATH change is needed."))
                        .frame(width: 260).padding()
                }
            Button(installationOnly ? tr("重新检查", "Check again") : tr("重试", "Retry"), systemImage: "arrow.clockwise",
                   action: {
                       if installationOnly { model.onCheckInstallation() } else { model.onRetry() }
                   })
                .buttonStyle(.borderless)
                .help(installationOnly ? tr("检查安装和运行状态", "Check installation and running status")
                      : tr("重新读取本机统计，不更新订阅。", "Read local counters without refreshing subscriptions."))
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 11)
    }
}
