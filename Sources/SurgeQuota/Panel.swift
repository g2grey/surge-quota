import SwiftUI
import QuotaCore
import QuotaPreferences

struct Panel: View {
    @ObservedObject var controller: Controller
    @ObservedObject private var model: PreferencesModel

    @ObservedObject private var bridge: PreferencesBridge
    @State private var expanded: UUID?

    init(controller: Controller) {
        self.controller = controller
        self.model = controller.preferences
        self.bridge = controller.preferences.bridge
    }

    var body: some View {
        content
            .disabled(controller.pending != nil)
            .overlay {
                if controller.pending != nil {
                    ZStack {
                        Rectangle().fill(.regularMaterial)
                        VStack(spacing: 12) {
                            Text(tr("放弃未保存的更改？", "Discard unsaved changes?")).font(.headline)
                            HStack {
                                Button(tr("放弃更改", "Discard changes"), role: .destructive) {
                                    controller.resolvePending(discard: true)
                                }
                                Button(tr("继续编辑", "Keep editing")) {
                                    controller.resolvePending(discard: false)
                                }.keyboardShortcut(.defaultAction)
                            }
                        }
                    }
                    .onExitCommand { controller.resolvePending(discard: false) }
                }
            }
            .onDisappear { expanded = nil }
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 28, height: 28)
                Text("Surge Quota").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button { controller.refresh() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 22, height: 22)
                }.buttonStyle(.borderless).disabled(!controller.access.canRefresh)
                    .help(tr("刷新", "Refresh")).accessibilityLabel(tr("刷新", "Refresh"))
                Button { controller.showSettings() } label: {
                    Image(systemName: "gearshape").frame(width: 22, height: 22)
                }.buttonStyle(.borderless).disabled(!controller.access.canNavigate)
                    .help(tr("设置", "Settings")).accessibilityLabel(tr("设置", "Settings"))
            }
            .padding(.horizontal, 15).padding(.vertical, 12)
            Divider()
            if let error = controller.panelError {
                Text(error).font(.callout).foregroundStyle(.orange).padding(10)
            }
            if model.quick == nil, let error = model.quickError {
                Text(tr("校准失败 · ", "Calibration failed · ") + error)
                    .font(.callout).foregroundStyle(.orange).padding(12)
            }
            if let note = controller.problem ?? controller.warning ?? (controller.degraded
                ? tr("实时监听暂停，定时采样仍在运行", "Live stream paused · periodic updates active") : nil) {
                HStack {
                    Image(systemName: "exclamationmark.circle")
                    Text(note).lineLimit(3)
                    Spacer()
                    if controller.problem == nil && controller.warning != nil {
                        Button(tr("设置", "Settings")) { controller.showMatching() }
                            .buttonStyle(.link).disabled(!controller.access.canNavigate)
                    } else {
                        Button(tr("重试", "Retry")) { controller.refresh() }
                            .buttonStyle(.link).disabled(!controller.access.canRefresh)
                    }
                }.font(.callout).foregroundStyle(.secondary).padding(12).background(.orange.opacity(0.08))
            }
            if controller.state.ledger.plans.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "chart.bar.doc.horizontal").font(.system(size: 27)).foregroundStyle(.secondary)
                    Text(tr("还没有套餐", "No plans yet")).font(.headline)
                    Text(tr("从 Surge 识别订阅，或手动添加套餐。", "Import from Surge or add a plan manually."))
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button(tr("添加套餐", "Add plan")) { controller.showSettings() }
                        .buttonStyle(.borderedProminent).padding(.top, 5)
                }.padding(24)
            } else if controller.state.ledger.plans.count > 3 {
                ScrollViewReader { proxy in
                    ScrollView { rows }.frame(height: 370)
                        .onChange(of: model.quick) { _, id in
                            if id != nil { proxy.scrollTo("quick", anchor: .bottom) }
                        }
                }
            } else {
                rows
            }
            Divider()
            if let version = controller.panelVersion {
                HStack {
                    Text(tr("发现新版本 ", "New version ") + version).lineLimit(1)
                    Spacer()
                    Button(tr("查看 ↗", "View ↗")) { controller.viewUpdate(version) }.buttonStyle(.link)
                    Button { controller.ignoreUpdate(version) } label: {
                        Image(systemName: "xmark").frame(width: 18, height: 18)
                    }.buttonStyle(.plain).help(tr("忽略此版本", "Skip this version"))
                        .accessibilityLabel(tr("忽略此版本", "Skip this version"))
                }.padding(.horizontal, 17).padding(.top, 9).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if controller.state.ledger.plans.isEmpty {
                    Text(tr("添加套餐后开始监测", "Monitoring starts after adding a plan"))
                } else if let last = controller.lastSuccess ?? controller.state.ledger.accounts.values.compactMap(\.sampledAt).max() {
                    Image(systemName: controller.problem == nil ? "clock" : "pause.circle")
                    Text(tr("最近采样", "Last sample"))
                    Text(last, format: .dateTime.hour().minute().second()).monospacedDigit().help(last.formatted())
                } else { Text(tr("等待首次采样", "Waiting for first sample")) }
                Spacer()
                Button(tr("退出", "Quit")) { NSApp.terminate(nil) }.buttonStyle(.plain).disabled(controller.access.quit == .blocked)
            }
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 17).padding(.vertical, 10)
        }.frame(width: 370).fixedSize(horizontal: false, vertical: true)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(controller.state.ledger.plans) { plan in
                if plan.id != controller.state.ledger.plans.first?.id { Divider().padding(.horizontal, 17) }
                MeterRow(meter: Meter(plan: plan, state: controller.state, now: controller.displayDate,
                                      conflict: controller.conflicts.contains(plan.id)),
                         missing: controller.missing.contains(plan.id),
                         reliable: controller.problem == nil && controller.lastSuccess != nil,
                         options: controller.state.options,
                         expanded: expanded == plan.id && model.quick == nil,
                         feedback: model.quick == nil && model.quickError == nil && controller.panelFeedback?.planID == plan.id
                            ? controller.panelFeedback?.message : nil,
                         toggle: { expanded = expanded == plan.id ? nil : plan.id },
                         open: { controller.showSettings(editID: plan.id, matching: $0) }) {
                    expanded = nil
                    if controller.access.keepEditor { controller.showSettings(editID: plan.id) }
                    else { controller.beginQuick(plan) }
                }.disabled(model.quick != nil || !controller.access.canNavigate)
                if model.quick == plan.id {
                    QuickCalibration(model: model) { controller.showSettings(editID: plan.id) }
                        .id("quick")
                }
            }
        }
    }
}

struct MeterRow: View {
    let meter: Meter
    var missing = false
    var reliable = true
    var options = Options()
    var expanded = false
    var feedback: String?
    var toggle: () -> Void = {}
    var open: (Bool) -> Void = { _ in }
    let calibrate: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var issue: MeterIssue? { MeterIssue(meter, missing: missing) }
    private var tone: Color {
        Color(nsColor: Palette.bar(meter.plan, menu: false, dark: scheme == .dark, pace: meter.pace,
                                   warningColors: options.warningColors && reliable && issue == nil, options: options))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(meter.plan.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).help(meter.plan.name)
                Spacer()
                if let issue {
                    Button(action: toggle) {
                        HStack(spacing: 3) {
                            Text(issue.title)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                        }
                    }.buttonStyle(.plain).foregroundStyle(.orange).fixedSize()
                } else if reliable, meter.ratio == 0 {
                    Text(tr("已耗尽", "Depleted")).foregroundStyle(.red)
                } else if reliable, meter.pace == .fast {
                    Text(tr("消耗偏快", "Ahead of pace")).foregroundStyle(.orange)
                }
                Button(tr("校准", "Adjust"), action: calibrate).buttonStyle(.link)
            }
            ViewThatFits(in: .horizontal) {
                HStack { balance.fixedSize(); Spacer(minLength: 4); timeLeft.fixedSize() }
                VStack(alignment: .leading, spacing: 4) { balance; timeLeft }
            }
            let summary = MeterPresentation.hint(meter, missing: missing, budget: reliable)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.11))
                    if let ratio = meter.ratio, ratio > 0 {
                        Capsule().fill(tone).frame(width: max(2, geo.size.width * ratio))
                    }
                    RoundedRectangle(cornerRadius: 1)
                        .fill(.primary).frame(width: 2, height: 13)
                        .background(.background, in: RoundedRectangle(cornerRadius: 2).inset(by: -1))
                        .offset(x: (geo.size.width-2) * meter.time)
                }.frame(height: 7)
            }.frame(height: 7).padding(.vertical, 6).contentShape(Rectangle())
                .help(summary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(meter.plan.name + " · " + summary + " · " + MeterPresentation.resetDate(meter))
                .padding(.vertical, -5)
            ViewThatFits(in: .horizontal) {
                HStack { usage.fixedSize(); Spacer(minLength: 4); reset.fixedSize() }
                VStack(alignment: .leading, spacing: 4) { usage; reset }
            }.font(.caption).foregroundStyle(.secondary)
            if let feedback {
                Text(feedback).font(.callout).foregroundStyle(.secondary)
            }
            if expanded, let issue { explanation(issue) }
        }
        .font(.system(size: 12)).monospacedDigit()
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private func explanation(_ issue: MeterIssue) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(issue.detail).fixedSize(horizontal: false, vertical: true)
            if !issue.matching, let date = meter.issueAt {
                Text((issue == .counterGap ? tr("检测到计数中断 ", "Gap detected ") :
                    tr("检测到错过重置 ", "Missed reset detected ")) + date.formatted()).font(.caption)
            }
            if let date = meter.lastCalibratedAt {
                Text(tr("最近校准 ", "Last adjusted ") + date.formatted()).font(.caption)
            }
            HStack {
                if issue.matching {
                    Button(tr("节点归属", "Proxy matching")) { open(true) }
                } else {
                    Button(tr("核对服务商用量", "Check provider usage")) { open(false) }
                    Spacer()
                    Button(tr("手动校准", "Adjust manually"), action: calibrate)
                }
            }.buttonStyle(.link)
        }.foregroundStyle(.secondary)
    }

    @ViewBuilder private var balance: some View {
        if let used = meter.used {
            let value = QuotaText.volume(meter.plan.quota - used, unit: meter.plan.unit) + " " + meter.plan.unit.rawValue
            Text(tr("流量剩余 ", "Data left ") + value + " · " + QuotaText.percent(meter.ratio)).fontWeight(.medium)
        } else {
            Text(tr("待校准", "Set starting usage")).foregroundStyle(.secondary)
        }
    }

    private var timeLeft: some View {
        Text(tr("时间剩余 ", "Time left ") + QuotaText.percent(meter.time)).foregroundStyle(.secondary)
    }

    private var usage: some View {
        let unit = meter.plan.unit
        let amount = meter.used.map { QuotaText.volume($0, unit: unit) } ?? "—"
        return Text(tr("已用 ", "Used ") + amount + " / " + QuotaText.volume(meter.plan.quota, unit: unit) + " " + unit.rawValue)
    }

    private var reset: some View {
        Text(meter.relativeReset).help(MeterPresentation.resetDate(meter))
    }
}
