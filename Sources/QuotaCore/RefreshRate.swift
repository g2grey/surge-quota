import Foundation

/// Uses only classified proxy speeds. Time is monotonic, never wall-clock time.
public struct RefreshRate: Sendable {
    public private(set) var interval = 60
    private var belowSince: TimeInterval?
    public init() {}

    public mutating func update(_ rates: [String:Double], owners: Set<String>, at now: TimeInterval) {
        let total = rates.reduce(0.0) { sum, entry in
            sum + (owners.contains(entry.key) && entry.value.isFinite ? max(0, entry.value) : 0)
        }
        if total >= 1_000_000 {
            interval = 5
            belowSince = nil
        } else if interval == 5 {
            if let since = belowSince {
                if now - since >= 15 { interval = 60; belowSince = nil }
            } else { belowSince = now }
        }
    }
}

public enum QuotaText {
    public static func percent(_ ratio: Double?) -> String {
        guard let ratio, ratio.isFinite else { return "—" }
        if ratio > 0 && ratio < 0.01 { return "<1%" }
        if ratio < 1 && ratio > 0.99 { return ">99%" }
        return "\(Int((min(1, max(0, ratio)) * 100).rounded()))%"
    }

    public static func visible(_ plans: [Plan]) -> [Plan] {
        let selected = plans.filter(\.pinned)
        return Array((selected.isEmpty ? plans : selected).prefix(3))
    }

    public static func label(_ plan: Plan, style: MenuStyle) -> String {
        if !plan.shortName.isEmpty { return String(plan.shortName.prefix(6)) }
        return String(plan.name.prefix(style == .initials ? 1 : 6))
    }

    public static func volume(_ bytes: Int64, unit: VolumeUnit) -> String {
        let value = Double(bytes) / Double(unit.bytes)
        if value > 0 && value < 0.01 { return "<0.01" }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }
}
