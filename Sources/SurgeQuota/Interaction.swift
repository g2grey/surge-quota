import Foundation
import QuotaCore

/// Recompute on invocation as well as when presenting a menu. A sample or an
/// editor can have changed state while AppKit was tracking a submenu.
struct MenuAccess {
    enum Quit { case blocked, confirm, ready }
    var editor = false, dirty = false, busy = false, confirming = false
    var preview = false, paused = false
    var quick = false, quickDirty = false, quickSaving = false
    var saving = false, closing = false, suspended = false
    var sampling = false, empty = false

    var canShowMenu: Bool { !quickDirty && !quickSaving && !closing && !confirming }
    var canRefresh: Bool { !empty && !sampling && !saving && !closing && !quickSaving && !busy && !suspended }
    var canNavigate: Bool { !quickSaving && !closing && !suspended }
    var keepEditor: Bool { editor || dirty || busy || confirming }
    var styleAllowed: Bool { canNavigate && !quick && !keepEditor && !saving }
    var quit: Quit {
        if closing || saving || busy || confirming || quickSaving { return .blocked }
        return dirty || preview || paused || quickDirty ? .confirm : .ready
    }
}

enum MeterIssue {
    case conflict, missing, counterGap, missedReset, uncertain

    init?(_ meter: Meter, missing: Bool) {
        if meter.reason == .conflict { self = .conflict }
        else if missing { self = .missing }
        else if meter.reason == .counterGap { self = .counterGap }
        else if meter.reason == .missedReset { self = .missedReset }
        else if meter.uncertain { self = .uncertain }
        else { return nil }
    }

    var matching: Bool { self == .conflict || self == .missing }
    var title: String {
        switch self {
        case .conflict: tr("归属冲突", "Proxy conflict")
        case .missing: tr("未匹配", "No match")
        case .counterGap: tr("计数中断", "Counter gap")
        case .missedReset: tr("错过重置", "Missed reset")
        case .uncertain: tr("可能漏计", "Check usage")
        }
    }

    var detail: String {
        switch self {
        case .conflict: tr("部分节点属于多个套餐，已排除。请调整归属，再核对用量。",
                            "Shared proxies are excluded. Fix matching, then check usage.")
        case .missing: tr("当前没有匹配的节点。请检查节点归属，再核对用量。",
                          "No current proxies match. Review matching, then check usage.")
        case .counterGap: tr("部分流量可能未计入，能确认的增量仍在累计。",
                             "Some traffic may be missing. Verified increments still count.")
        case .missedReset: tr("无法拆分跨期用量。可校准本期用量，或等待下次正常重置。",
                              "Traffic across the reset can't be split. Adjust usage or wait for the next normal reset.")
        case .uncertain: tr("可能有流量未计入，旧记录没有具体原因。能确认的增量仍在累计。",
                            "Some usage may be missing. Older records give no reason. Verified increments still count.")
        }
    }
}

enum MeterPresentation {
    static func hint(_ meter: Meter, missing: Bool, budget: Bool = false) -> String {
        let balance = meter.used.map {
            tr("剩余 ", "Left ") + QuotaText.volume(meter.plan.quota - $0, unit: meter.plan.unit) + " " + meter.plan.unit.rawValue
        } ?? tr("待校准", "Set starting usage")
        var parts = [balance, meter.relativeReset]
        if let issue = MeterIssue(meter, missing: missing) { parts.append(issue.title) }
        else if budget, let amount = meter.budget { parts.append(amount) }
        return parts.joined(separator: " · ")
    }

    static func resetDate(_ meter: Meter) -> String {
        var format = Date.FormatStyle.dateTime.year().month(.abbreviated).day().hour().minute()
        format.timeZone = TimeZone(identifier: meter.plan.timeZone) ?? .current
        return meter.end.formatted(format) + " · " + meter.plan.timeZone
    }
}


/// A closing window may be reused before the next main-loop turn.
struct SettingsLifecycle {
    private var closing: UUID?

    mutating func open() { closing = nil }
    mutating func close() -> UUID {
        let ticket = UUID()
        closing = ticket
        return ticket
    }
    func shouldHide(_ ticket: UUID) -> Bool { closing == ticket }
}
