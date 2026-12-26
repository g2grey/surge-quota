import SwiftUI
import QuotaCore

@MainActor
final class EditorSession {
    var cancelImport: (@MainActor () -> Task<Void, Never>?)?
    var cancelProvider: (@MainActor () -> Task<Void, Never>?)?
}

@MainActor
public final class PreferencesModel: ObservableObject {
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
    public var onOptions: @MainActor (Options) async throws -> Void = { _ in throw CancellationError() }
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
        guard !isEditing, quick == nil else { return nil }
        let session = EditorSession()
        editor = session
        return session
    }

    func closeEditor(_ session: EditorSession) {
        guard editor === session else { return }
        let importing = session.cancelImport
        let checking = session.cancelProvider
        session.cancelImport = nil
        session.cancelProvider = nil
        _ = importing?()
        _ = checking?()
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
    case plan(Plan, EditStamp?, calibrating: Bool)
    case importing(ImportMethod)
}

public struct PreferencesView: View {
    @ObservedObject private var model: PreferencesModel
    @State private var route: (session: EditorSession, selection: Selection)?
    @State private var removing: Plan?
    @State private var showGeneral = false
    @State private var error: String?
    @State private var busy = false
    @State private var copied = false

    public init(model: PreferencesModel, editID: UUID? = nil, add: Bool = false) {
        self.model = model
        let target = model.plans.first { $0.id == editID }
        if (target != nil || add), let session = model.openEditor() {
            _route = State(initialValue: (session, .plan(target ?? Plan(), target.map(model.stamp), calibrating: target != nil)))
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
        Group {
            if let route {
                switch route.selection {
                case .importing(let method):
                    ImportView(model: model, session: route.session, method: method) { finish(route.session) }
                        .id(ObjectIdentifier(route.session))
                case let .plan(plan, stamp, calibrating):
                    PlanEditor(model: model, session: route.session, plan: plan, stamp: stamp,
                               calibrating: calibrating) { finish(route.session) }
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
            Picker(tr("设置", "Settings"), selection: $showGeneral) {
                Label(tr("套餐", "Plans"), systemImage: "square.stack.3d.up").tag(false)
                Label(tr("通用", "General"), systemImage: "slider.horizontal.3").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 260)
            .padding(.vertical, 14)
            Divider()
            if showGeneral {
                general
            } else if model.plans.isEmpty {
                ContentUnavailableView {
                    Label(tr("添加第一个套餐", "Add your first plan"), systemImage: "chart.bar.xaxis")
                } description: {
                    Text(tr("从当前配置自动识别套餐，确认后再保存。也可以粘贴订阅链接或手动添加。",
                            "Find plans in the active profile and review them before saving."))
                } actions: {
                    addButtons
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                plans
            }
            Divider()
            ConnectionBar(model: model, busy: busy)
        }
        .disabled(busy || model.quick != nil)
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

    private var addButtons: some View {
        HStack(spacing: 10) {
            Button { open(.importing(.local)) } label: {
                Label(tr("从 Surge 导入", "Import from Surge"), systemImage: "square.and.arrow.down")
            }.buttonStyle(.borderedProminent)
            Button { open(.importing(.link)) } label: {
                Label(tr("粘贴订阅链接", "Paste Link"), systemImage: "link")
            }
            Button { open(.plan(Plan(), nil, calibrating: false)) } label: {
                Label(tr("手动添加", "Add Manually"), systemImage: "plus")
            }
            .keyboardShortcut("n", modifiers: .command)
        }
        .fixedSize()
    }

    private var plans: some View {
        VStack(spacing: 0) {
            HStack {
                Text(model.plans.contains(where: \.pinned)
                     ? tr("菜单栏显示前三个置顶套餐", "First three pins appear in the menu bar")
                     : tr("菜单栏显示前三个套餐", "First three plans appear in the menu bar"))
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer()
                addButtons
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            List {
                ForEach(model.plans) { plan in
                    planRow(plan)
                }
            }
            .listStyle(.inset)
        }
    }

    private func planRow(_ plan: Plan) -> some View {
        let used = model.usage[plan.id]
        let index = model.plans.firstIndex { $0.id == plan.id } ?? 0
        let visible = QuotaText.visible(model.plans).contains { $0.id == plan.id }
        return HStack(spacing: 14) {
            Image(systemName: visible ? "pin.fill" : (plan.pinned ? "pin" : "pin.slash"))
                .foregroundStyle(visible ? Color.accentColor : Color.secondary)
                .frame(width: 18)
                .accessibilityLabel(visible ? tr("菜单栏显示", "In menu bar") : tr("仅在面板显示", "Panel only"))
            VStack(alignment: .leading, spacing: 5) {
                Text(plan.name).font(.headline).lineLimit(1).help(plan.name)
                let value = used.map { tr("已用 ", "Used ") + Amount.display($0, in: plan.unit) } ?? tr("待校准", "Not calibrated")
                Text("\(value) / \(Amount.display(plan.quota, in: plan.unit))")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                Button { reorder(index, by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0).help(tr("上移", "Move up")).accessibilityLabel(tr("上移", "Move up"))
                Button { reorder(index, by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index + 1 >= model.plans.count).help(tr("下移", "Move down")).accessibilityLabel(tr("下移", "Move down"))
            }
            .buttonStyle(.borderless)
            Button(tr("校准", "Calibrate")) { open(.plan(plan, model.stamp(plan), calibrating: true)) }
                .buttonStyle(.bordered)
            Button(tr("编辑", "Edit")) { open(.plan(plan, model.stamp(plan), calibrating: false)) }
                .buttonStyle(.bordered)
            Menu {
                Button(plan.pinned ? tr("取消置顶", "Unpin") : tr("置顶到菜单栏", "Pin to menu bar")) {
                    var updated = plan
                    updated.pinned.toggle()
                    let stamp = model.stamp(plan)
                    perform { try await model.onSave(updated, nil, stamp, false) }
                }
                Divider()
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

    private func reorder(_ index: Int, by step: Int) {
        var ids = model.plans.map(\.id)
        guard ids.indices.contains(index), ids.indices.contains(index + step) else { return }
        ids.swapAt(index, index + step)
        perform { try await model.onOrder(ids) }
    }

    private func presented<T>(_ binding: Binding<T?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil }, set: { if !$0 { binding.wrappedValue = nil } })
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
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

    private var general: some View {
        Form {
            Section(tr("菜单栏", "Menu bar")) {
                Picker(tr("显示样式", "Style"), selection: option(\.style)) {
                    Text(tr("进度条", "Progress")).tag(QuotaCore.MenuStyle.progress)
                    Text(tr("首字母", "Initials")).tag(QuotaCore.MenuStyle.initials)
                    Text(tr("双行", "Two lines")).tag(QuotaCore.MenuStyle.stacked)
                }
                .pickerStyle(.segmented)
                Text(tr("数字和彩条表示剩余流量，竖线表示剩余时间。彩条短于竖线时消耗偏快。",
                        "Numbers and bars show quota left. The marker shows time left. A shorter bar means high usage."))
                    .font(.callout).foregroundStyle(.secondary)
                Toggle(tr("登录时启动", "Open at login"), isOn: option(\.login))
                if !model.loginStatus.isEmpty { Text(model.loginStatus).font(.caption).foregroundStyle(.secondary) }
            }
            Section(tr("提醒", "Alerts")) {
                Toggle(tr("允许通知", "Enable notifications"), isOn: option(\.reminders.enabled))
                if !model.notificationStatus.isEmpty {
                    Text(model.notificationStatus).font(.caption).foregroundStyle(.secondary)
                }
                Group {
                    Toggle(tr("额度耗尽", "Allowance exhausted"), isOn: option(\.reminders.empty))
                    reminder(tr("低余额", "Low balance"), \.reminders.low, \.reminders.lowPercent, "%")
                    reminder(tr("消耗过快", "High usage"), \.reminders.fast, \.reminders.fastPercent, tr(" 个百分点", " pp"))
                    Text(tr("剩余流量降至所选比例或比剩余时间落后所选百分点时提醒。每个套餐、每类提醒每周期最多一次。",
                            "Alert when quota left drops to the selected percentage or trails time left by the selected points. Once per type, plan and cycle."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                .disabled(!model.options.reminders.enabled)
            }
            Section(tr("Agent 命令行", "Agent CLI")) {
                Toggle(tr("允许本机命令行写入", "Allow local CLI writes"), isOn: option(\.cliWrite))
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
        .safeAreaInset(edge: .bottom) {
            if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
               let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                Text("Surge Quota  \(version) (\(build))")
                    .font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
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
    }
}

struct ConnectionBar: View {
    @ObservedObject var model: PreferencesModel
    var busy: Bool

    var body: some View {
        HStack(spacing: 8) {
            if busy { ProgressView().controlSize(.small) }
            else { Image(systemName: "waveform.path.ecg") }
            Text(model.connection.isEmpty ? tr("正在检查连接…", "Checking connection…") : model.connection)
                .lineLimit(2).help(model.connection)
            Spacer()
            Button(tr("重试", "Retry"), systemImage: "arrow.clockwise", action: model.onRetry)
                .buttonStyle(.borderless)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 11)
    }
}
