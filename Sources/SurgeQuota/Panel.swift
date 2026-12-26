import SwiftUI
import QuotaCore

struct Panel: View {
    @ObservedObject var controller: Controller

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 28, height: 28)
                Text("Surge Quota").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button { controller.refresh() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 22, height: 22)
                }.buttonStyle(.borderless).disabled(controller.refreshing)
                    .help(tr("刷新", "Refresh")).accessibilityLabel(tr("刷新", "Refresh"))
                Button { controller.showSettings() } label: {
                    Image(systemName: "gearshape").frame(width: 22, height: 22)
                }.buttonStyle(.borderless).help(tr("设置", "Settings")).accessibilityLabel(tr("设置", "Settings"))
            }
            .padding(.horizontal, 15).padding(.vertical, 12)
            Divider()
            if let note = controller.problem ?? controller.warning ?? (controller.degraded
                ? tr("实时监听暂停，定时采样仍在运行", "Live stream paused · periodic updates active") : nil) {
                HStack {
                    Image(systemName: "exclamationmark.circle")
                    Text(note).lineLimit(3)
                    Spacer()
                    if controller.problem == nil && controller.warning != nil {
                        Button(tr("设置", "Settings")) { controller.showSettings() }.buttonStyle(.link)
                    } else {
                        Button(tr("重试", "Retry")) { controller.refresh() }
                            .buttonStyle(.link).disabled(controller.refreshing)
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
                ScrollView { rows }.frame(height: 370)
            } else {
                rows
            }
            Divider()
            HStack {
                if let last = controller.lastSuccess ?? controller.state.ledger.accounts.values.compactMap(\.sampledAt).max() {
                    Image(systemName: controller.problem == nil ? "clock" : "pause.circle")
                    Text(tr("最近采样", "Last sample"))
                    Text(last, format: .dateTime.hour().minute().second()).monospacedDigit().help(last.formatted())
                } else { Text(tr("等待首次采样", "Waiting for first sample")) }
                Spacer()
                Button(tr("退出", "Quit")) { NSApp.terminate(nil) }.buttonStyle(.plain).keyboardShortcut("q")
            }
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 17).padding(.vertical, 10)
        }.frame(width: 370).fixedSize(horizontal: false, vertical: true)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(controller.state.ledger.plans) { plan in
                if plan.id != controller.state.ledger.plans.first?.id { Divider().padding(.horizontal, 17) }
                MeterRow(meter: Meter(plan: plan, state: controller.state, now: controller.displayDate)) {
                    controller.showSettings(editID: plan.id)
                }
            }
        }
    }
}

struct MeterRow: View {
    let meter: Meter
    let calibrate: () -> Void
    private var tone: Color {
        guard let ratio = meter.ratio else { return .secondary }
        if ratio == 0 { return .red }
        return ratio < meter.time ? .orange : Color(nsColor: .systemTeal)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(meter.plan.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).help(meter.plan.name)
                Spacer()
                if meter.uncertain {
                    Text(tr("可能漏计", "Check usage")).foregroundStyle(.orange)
                } else if let ratio = meter.ratio, ratio < meter.time {
                    Text(ratio == 0 ? tr("已耗尽", "Depleted") : tr("消耗偏快", "Ahead of pace")).foregroundStyle(tone)
                }
                Button(tr("校准", "Adjust"), action: calibrate).buttonStyle(.link)
            }
            HStack {
                if let ratio = meter.ratio {
                    Text(tr("流量剩余 ", "Data left ") + QuotaText.percent(ratio)).fontWeight(.medium)
                } else {
                    Text(tr("待校准", "Set starting usage")).foregroundStyle(.secondary)
                }
                Spacer()
                Text(tr("时间剩余 ", "Time left ") + QuotaText.percent(meter.time)).foregroundStyle(.secondary)
            }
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
            }.frame(height: 7).padding(.vertical, 1).accessibilityHidden(true)
            HStack {
                let unit = meter.plan.unit
                let amount = meter.used.map { QuotaText.volume($0, unit: unit) } ?? "—"
                Text(tr("已用 ", "Used ") + amount + " / " + QuotaText.volume(meter.plan.quota, unit: unit) + " " + unit.rawValue)
                Spacer(minLength: 4)
                Text(tr("重置 ", "Resets ") + resetDate)
                    .help(meter.plan.timeZone)
            }.font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
        }
        .font(.system(size: 12)).monospacedDigit()
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private var resetDate: String {
        var format = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
        format.timeZone = TimeZone(identifier: meter.plan.timeZone) ?? .current
        return meter.end.formatted(format)
    }
}
