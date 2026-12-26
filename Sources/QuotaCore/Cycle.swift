import Foundation

/// A half-open interval in the plan's chosen time zone.
public struct Cycle: Codable, Equatable, Sendable {
    public let start: Date
    public let end: Date

    public init(plan: Plan, at date: Date) {
        // The editor may be presenting an incomplete plan. An empty interval is
        // safe for preview; the ledger rejects it before committing any state.
        guard let bounds = Self.bounds(plan, date) else {
            start = date
            end = date
            return
        }
        start = bounds.0
        end = bounds.1
    }

    public func remaining(at date: Date) -> Double {
        guard end > start else { return 0 }
        return max(0, min(1, end.timeIntervalSince(date) / end.timeIntervalSince(start)))
    }

    private static func bounds(_ plan: Plan, _ date: Date) -> (Date, Date)? {
        guard date.timeIntervalSinceReferenceDate.isFinite,
              (1...31).contains(plan.day), (0..<24).contains(plan.hour), (0..<60).contains(plan.minute),
              let zone = TimeZone(identifier: plan.timeZone) else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func reset(in month: Date) -> Date? {
            // Always start from the configured day so a February clamp is temporary.
            guard let days = calendar.range(of: .day, in: .month, for: month) else { return nil }
            var components = calendar.dateComponents([.year, .month], from: month)
            components.day = min(plan.day, days.count)
            guard let day = calendar.date(from: components) else { return nil }
            if calendar.component(.day, from: day) != components.day {
                // In rare date-line transitions an entire local day can be skipped.
                return day
            }
            return calendar.date(bySettingHour: plan.hour, minute: plan.minute, second: 0, of: day,
                                 matchingPolicy: .nextTime, repeatedTimePolicy: .first)
        }

        guard let month = calendar.dateInterval(of: .month, for: date),
              let edge = reset(in: month.start) else { return nil }
        if date < edge {
            guard let previous = reset(in: month.start.addingTimeInterval(-1)) else { return nil }
            return (previous, edge)
        }
        guard let next = reset(in: month.end) else { return nil }
        return (edge, next)
    }
}
