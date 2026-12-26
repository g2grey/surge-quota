import QuotaCore
import SwiftUI

/// Both editors work on a draft. An import has no monthly day until explicitly chosen.
struct ResetSection: View {
    @Binding var plan: Plan
    @Binding var monthlyDay: Int
    @State private var previousFixed: FixedReset?

    private var mode: Binding<Bool> {
        Binding(get: { plan.fixedReset != nil }, set: { fixed in
            guard fixed != (plan.fixedReset != nil) else { return }
            // Don't silently invent a reset date from today's date or the subscription expiry.
            if fixed {
                plan.fixedReset = previousFixed ?? FixedReset(days: 30, year: 0, month: 0, day: 0)
            } else {
                previousFixed = plan.fixedReset
                plan.fixedReset = nil
            }
        })
    }

    var body: some View {
        Section(tr("重置周期", "Reset cycle")) {
            Picker(tr("重置方式", "Schedule"), selection: mode) {
                Text(tr("自然月", "Monthly")).tag(false)
                Text(tr("固定天数", "Fixed days")).tag(true)
            }
            .pickerStyle(.segmented)
            .help(tr("每月同一天重置选自然月，每隔指定天数重置选固定天数。",
                     "Choose Monthly for the same day each month, or Fixed days to count days between resets."))
            if let reset = plan.fixedReset {
                fixedFields(reset)
            } else {
                Picker(tr("每月重置日", "Day of month"), selection: $monthlyDay) {
                    if monthlyDay == 0 { Text(tr("请选择", "Choose")).tag(0) }
                    ForEach(1...31, id: \.self) { day in
                        Text(tr("\(day) 日", "Day \(day)")).tag(day)
                    }
                }
                .help(tr("短月按月末重置，下个月恢复原定日期。",
                         "Short months reset on the last day. The configured day resumes next month."))
                if monthlyDay > 28 {
                    note(tr("短月在月末重置，下月恢复原定日期。",
                            "Short months reset on the last day. The original day resumes next month."))
                }
            }
            LabeledContent(tr("重置时刻", "Reset time")) {
                Picker(tr("小时", "Hour"), selection: $plan.hour) {
                    ForEach(0...23, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                }.labelsHidden().frame(width: 65)
                Text(":")
                Picker(tr("分钟", "Minute"), selection: $plan.minute) {
                    ForEach(0...59, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                }.labelsHidden().frame(width: 65)
            }
            .help(tr("按套餐时区的 24 小时制填写。", "Enter the time on a 24-hour clock in the plan’s time zone."))
            LabeledContent(tr("时区", "Time zone")) {
                ZonePicker(zone: $plan.timeZone)
                    .help(tr("选择服务商使用的时区，不随电脑时区自动更改。",
                             "Choose the provider’s time zone. Changing the Mac’s time zone won’t move the reset."))
            }
            LabeledContent(tr("下次重置", "Next reset"), value: nextReset)
        }
    }

    private func note(_ message: String) -> some View {
        Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var nextReset: String {
        var preview = plan
        if preview.fixedReset == nil { preview.day = monthlyDay }
        let cycle = Cycle(plan: preview, at: Date())
        guard cycle.start < cycle.end else { return "—" }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: plan.timeZone)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: cycle.end)
    }

    private var interval: Binding<String> {
        Binding(get: {
            guard let days = plan.fixedReset?.days, days != 0 else { return "" }
            return String(days)
        }, set: { text in
            let valid = text.utf8.count <= 3 && text.utf8.allSatisfy { (48...57).contains($0) }
            plan.fixedReset?.days = valid ? (Int(text) ?? 0) : 0
        })
    }

    @ViewBuilder
    private func fixedFields(_ rule: FixedReset) -> some View {
        LabeledContent(tr("间隔天数", "Days between resets")) {
            ForEach([30, 31], id: \.self) { count in
                Button(tr("\(count) 天", "\(count) days")) { plan.fixedReset?.days = count }
                    .disabled(count == rule.days)
                    .help(tr("每隔 \(count) 个日历日重置", "Reset every \(count) calendar days"))
            }
            TextField(tr("自定义天数", "Custom days"), text: interval, prompt: Text("1–365"))
                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 64)
                .textFieldStyle(.roundedBorder)
                .help(tr("输入 1 到 365 之间的整数，按当地日历计天。",
                         "Enter 1 to 365 whole days, counted on the local calendar."))
        }
        if !FixedReset.range.contains(rule.days) {
            note(tr("请输入 1～365 之间的整数。", "Enter a whole number from 1 to 365."))
        }
        LabeledContent(tr("已知重置日期", "Known reset date")) {
            if rule.year == 0 {
                Button(tr("使用今天", "Use today")) { setAnchor(Date()) }
                    .help(tr("仅在今天为重置日时使用。", "Use only if today is a reset day."))
            }
            DatePicker(tr("已知重置日期", "Known reset date"),
                       selection: Binding(get: {
                           guard rule.year != 0 else { return Date() }
                           return calendar.date(from: DateComponents(year: rule.year, month: rule.month, day: rule.day)) ?? Date()
                       }, set: setAnchor),
                       displayedComponents: .date)
                .labelsHidden()
                .environment(\.calendar, calendar)
                .environment(\.timeZone, calendar.timeZone)
                .help(tr("选择上次或下次重置的日期，不要使用订阅到期日。",
                         "Choose a previous or upcoming reset date, not the subscription expiry date."))
        }
        if rule.year == 0 {
            note(tr("选择上次或下次重置的日期。若今天重置，请点「使用今天」。",
                    "Choose a previous or upcoming reset. If it resets today, click Use today."))
        } else {
            note(tr("按套餐时区的日历天数推算。到期日不代表重置日。",
                    "Days follow the plan’s time zone. Expiry does not determine the reset date."))
        }
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: plan.timeZone) ?? .current
        return calendar
    }

    private func setAnchor(_ date: Date) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              let days = plan.fixedReset?.days else { return }
        plan.fixedReset = FixedReset(days: days, year: year, month: month, day: day)
    }
}

struct ImportResetButton: View {
    @Binding var row: ImportDraft
    @State private var showing = false

    private var label: String {
        guard row.hasReset else { return tr("请选择", "Choose") }
        if let reset = row.draft.plan.fixedReset { return tr("\(reset.days) 天", "\(reset.days) days") }
        return tr("每月 \(row.day) 日", "Day \(row.day)")
    }

    var body: some View {
        Button(label) { showing = true }
            .lineLimit(1)
            .help(tr("设置自然月或固定天数、重置日期、时刻和时区。",
                     "Set monthly or fixed-day resets, date, time and time zone."))
            .accessibilityLabel(tr("重置周期", "Reset cycle") + " · " + label)
            .popover(isPresented: $showing) {
                VStack(spacing: 0) {
                    Form {
                        ResetSection(plan: $row.draft.plan, monthlyDay: $row.day)
                    }
                    .formStyle(.grouped)
                    Divider()
                    Button(tr("完成", "Done")) { showing = false }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!row.hasReset)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .frame(width: 430, height: row.draft.plan.fixedReset == nil ? 346 : 410)
            }
    }
}

private struct ZonePicker: View {
    @Binding var zone: String
    @State private var showing = false
    @State private var query = ""

    var body: some View {
        Button(zone) { query = ""; showing = true }
            .popover(isPresented: $showing) {
                VStack(spacing: 8) {
                    TextField(tr("搜索时区", "Search time zones"), text: $query)
                        .textFieldStyle(.roundedBorder)
                    Button(tr("使用本机时区", "Use current time zone")) {
                        zone = TimeZone.current.identifier
                        showing = false
                    }
                    List(TimeZone.knownTimeZoneIdentifiers.filter {
                        query.isEmpty || $0.localizedCaseInsensitiveContains(query)
                    }, id: \.self) { identifier in
                        Button(identifier) { zone = identifier; showing = false }.buttonStyle(.plain)
                    }
                }
                .padding(12).frame(width: 300, height: 330)
            }
    }
}
