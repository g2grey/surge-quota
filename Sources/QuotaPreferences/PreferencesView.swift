import SwiftUI
import QuotaCore

@MainActor
public final class PreferencesModel: ObservableObject {
    public var isEditing = false
    @Published public var plans: [Plan] = []
    @Published public var nodes: [Node] = []
    @Published public var usage: [UUID: Int64] = [:]
    @Published public var options = Options()
    @Published public var notificationStatus = ""
    @Published public var loginStatus = ""
    @Published public var connection = ""

    public var onSave: @MainActor (Plan, Int64?) async throws -> Void = { _, _ in throw CancellationError() }
    public var onRemove: @MainActor (UUID) async throws -> Void = { _ in throw CancellationError() }
    public var onOrder: @MainActor ([UUID]) async throws -> Void = { _ in throw CancellationError() }
    public var onOptions: @MainActor (Options) async throws -> Void = { _ in throw CancellationError() }
    public var onRetry: @MainActor () -> Void = {}
    public var onDiscover: @MainActor () async throws -> [ImportCandidate] = { throw CancellationError() }
    public var onReadUsage: @MainActor (Set<String>) async throws -> [ImportCandidate] = { _ in throw CancellationError() }
    public var onReadLink: @MainActor (String) async throws -> [ImportCandidate] = { _ in throw CancellationError() }
    public var onImport: @MainActor ([ImportSelection]) async throws -> Void = { _ in throw CancellationError() }
    public var cancelImport: (@MainActor () -> Task<Void, Never>?)?

    public init() {}
}

private struct Selection {
    let plan: Plan
    let isNew: Bool
    let calibrating: Bool

    init(_ plan: Plan? = nil, calibrating: Bool = false) {
        self.plan = plan ?? Plan()
        isNew = plan == nil
        self.calibrating = calibrating
    }
}

public struct PreferencesView: View {
    @ObservedObject private var model: PreferencesModel
    @State private var editing: Selection?
    @State private var importing: ImportMethod?
    @State private var removing: Plan?
    @State private var showGeneral = false
    @State private var error: String?
    @State private var busy = false

    public init(model: PreferencesModel, editID: UUID? = nil, add: Bool = false) {
        self.model = model
        let target = model.plans.first { $0.id == editID }
        _editing = State(initialValue: target.map { Selection($0, calibrating: true) } ?? (add ? Selection() : nil))
    }

    public var body: some View {
        Group {
            if let importing {
                ImportView(model: model, method: importing) { self.importing = nil }
            } else if let editing {
                PlanEditor(model: model, plan: editing.plan, isNew: editing.isNew,
                           calibrating: editing.calibrating) { self.editing = nil }
                    .id(editing.plan.id)
                    .onAppear { model.isEditing = true }
                    .onDisappear { model.isEditing = false }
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
        .disabled(busy)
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
            Button { importing = .local } label: {
                Label(tr("从 Surge 导入", "Import from Surge"), systemImage: "square.and.arrow.down")
            }.buttonStyle(.borderedProminent)
            Button { importing = .link } label: {
                Label(tr("粘贴订阅链接", "Paste Link"), systemImage: "link")
            }
            Button { editing = Selection() } label: {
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
            Button(tr("校准", "Calibrate")) { editing = Selection(plan, calibrating: true) }
                .buttonStyle(.bordered)
            Button(tr("编辑", "Edit")) { editing = Selection(plan) }
                .buttonStyle(.bordered)
            Menu {
                Button(plan.pinned ? tr("取消置顶", "Unpin") : tr("置顶到菜单栏", "Pin to menu bar")) {
                    var updated = plan
                    updated.pinned.toggle()
                    perform { try await model.onSave(updated, nil) }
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
