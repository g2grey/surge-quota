import SwiftUI
import QuotaCore

public enum SettingsTarget: Equatable {
    case resume, plans, matching(UUID), manual(UUID), more(UUID), provider(UUID)

    var id: UUID? {
        switch self {
        case .resume, .plans: nil
        case let .matching(id), let .manual(id), let .more(id), let .provider(id): id
        }
    }

    func prefersProvider(_ plan: Plan) -> Bool {
        switch self {
        case .provider: true
        case .more: PlanDraft(plan).canCheckProvider(plan)
        default: false
        }
    }
}

public struct AllowanceConflict: Error {
    public let used: Int64
    public init(used: Int64) { self.used = used }
}

func proxyCountText(_ count: Int) -> String {
    tr("\(count) 个节点", count == 1 ? "1 proxy" : "\(count) proxies")
}

extension PreferencesModel {
    func usageSummary(_ plan: Plan, feedback: Bool) -> String {
        if let issue = bridge.notices[plan.id] { return issue }
        if feedback, let result = bridge.feedback, result.planID == plan.id { return result.message }
        let prefix = bridge.sampleStatus == .current ? tr("已用 ", "Used ") : tr("上次记录 ", "Last recorded ")
        let reading = usage[plan.id].map { prefix + Amount.display($0, in: plan.unit) } ?? tr("待校准", "Not calibrated")
        return reading + " / " + Amount.display(plan.quota, in: plan.unit)
    }

    func matchingSummary(_ plan: Plan) -> String {
        if bridge.checkMatching.contains(plan.id) { return bridge.notices[plan.id] ?? "—" }
        if bridge.sampleStatus == .waiting { return tr("等待采样", "Awaiting sample") }
        let matched = MatchPreview(plan: plan, others: plans, nodes: nodes).matched.count
        let summary = proxyCountText(matched)
        return bridge.sampleStatus == .stale ? tr("上次记录 ", "Last recorded ") + summary : summary
    }
}

struct BackButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "chevron.backward")
        }.keyboardShortcut("[", modifiers: .command)
    }
}

enum DetailControl: Hashable { case edit(PlanEditor.Page), automatic }

extension Cycle {
    func shortRange(in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let sameYear = calendar.isDate(start, equalTo: end, toGranularity: .year)
        let short = Date.FormatStyle(calendar: calendar, timeZone: zone).month(.abbreviated).day()
        let style = sameYear ? short : short.year()
        return start.formatted(style) + " – " + end.formatted(style)
    }
}

struct PlanDetail: View {
    @ObservedObject var model: PreferencesModel
    @ObservedObject var bridge: PreferencesBridge
    let plan: Plan
    let back: () -> Void
    let edit: (PlanEditor.Page) -> Void
    let automatic: () -> Void
    var origin: DetailControl?
    var adjusting = false
    @FocusState private var focused: DetailControl?

    private func row(_ title: String, _ value: String, note: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title)
                    Spacer()
                    Text(value).foregroundStyle(.secondary)
                    Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary)
                }
                if let note {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BackButton(title: tr("返回套餐列表", "Back to Plans"), action: back)
                Spacer()
                Text(plan.name).lineLimit(1).font(.headline).help(plan.name)
            }.padding()
            Divider()
            Form {
                usage
                Section(tr("套餐设置", "Plan settings")) {
                    row(tr("基本信息与周期", "Details & Reset"), summary) { edit(.details) }
                        .focused($focused, equals: .edit(.details))
                    row(tr("节点归属", "Matching"), model.matchingSummary(plan)) { edit(.matching) }
                        .focused($focused, equals: .edit(.matching))
                    row(tr("自动校准", "Automatic Adjustments"), automaticStatus, note: automaticNote, action: automatic)
                        .focused($focused, equals: .automatic)
                    if bridge.paused.contains(plan.id) {
                        HStack {
                            Text(StopAutomatic.pauseNotice).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            StopAutomatic(model: model, bridge: bridge, plan: plan, managing: true).fixedSize()
                        }
                    }
                    row(tr("配色", "Colors"), plan.appearance == nil ? tr("跟随全局", "Global") : tr("单独配色", "Custom")) { edit(.colors) }
                        .focused($focused, equals: .edit(.colors))
                }
            }.formStyle(.grouped)
        }
        .task(id: adjusting) {
            guard !adjusting, let origin else { return }
            await Task.yield()
            focused = origin
        }
        .onExitCommand(perform: back)
    }

    private var summary: String {
        let interval = plan.fixedReset.map { tr("每 \($0.days) 天", "Every \($0.days) days") }
            ?? tr("每月 \(plan.day) 日", "Day \(plan.day) monthly")
        return Amount.display(plan.quota, in: plan.unit) + " · " + interval
    }

    private var automaticStatus: String {
        if bridge.paused.contains(plan.id) { return tr("已暂停", "Paused") }
        return bridge.automatic.contains(plan.id) ? tr("已开启", "On") : tr("未开启", "Off")
    }

    private var automaticNote: String? {
        guard bridge.automatic.contains(plan.id), !bridge.paused.contains(plan.id) else { return nil }
        return bridge.autoMessage[plan.id]
    }

    private var zone: TimeZone { TimeZone(identifier: plan.timeZone) ?? .current }

    private func date(_ value: Date) -> String {
        value.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened,
                                         calendar: Calendar(identifier: .gregorian), timeZone: zone))
    }

    private var usage: some View {
        let cycle = Cycle(plan: plan, at: Date())
        let range = date(cycle.start) + " – " + date(cycle.end) + " · " + plan.timeZone
        return Section {
            if let issue = bridge.notices[plan.id] {
                VStack(alignment: .leading, spacing: 4) {
                    Text(issue).foregroundStyle(.orange)
                    if !bridge.checkMatching.contains(plan.id), let since = bridge.issueAt[plan.id] {
                        Text(tr("首次发现异常 ", "Issue since ") + date(since)).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            if let used = model.usage[plan.id] {
                let label = bridge.sampleStatus != .current ? tr("上次记录", "Last recorded")
                    : bridge.notices[plan.id] == nil ? tr("已用", "Used") : tr("本机记录", "Local reading")
                LabeledContent(label, value: Amount.display(used, in: plan.unit) + " / " + Amount.display(plan.quota, in: plan.unit))
                LabeledContent(tr("剩余", "Remaining"), value: Amount.display(plan.quota - used, in: plan.unit))
            } else { Text(tr("待校准", "Not calibrated")) }
            if let feedback = bridge.feedback, feedback.planID == plan.id { Text(feedback.message) }
            LabeledContent(tr("下次重置", "Next reset"), value: date(cycle.end) + " · " + plan.timeZone)
            LabeledContent(tr("本期起止", "Current cycle"), value: cycle.shortRange(in: zone))
                .contentShape(Rectangle())
                .help(range)
                .accessibilityValue(range)
            LabeledContent(tr("最近校准", "Last adjusted"), value: bridge.calibratedAt[plan.id].map(date) ?? "—")
        } header: {
            HStack {
                Text(tr("本期用量", "Current usage"))
                Spacer()
                Button(tr("校准…", "Adjust…")) { edit(.usage) }
                    .focused($focused, equals: .edit(.usage))
            }
        }
    }
}
