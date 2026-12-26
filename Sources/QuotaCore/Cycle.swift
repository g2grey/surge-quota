import Foundation

/// The anchor is a Gregorian date in the plan's time zone, not an instant.
/// A user can supply either a previous or an upcoming known reset.
public struct FixedReset: Codable, Equatable, Sendable {
    public static let range = 1...365
    public var days: Int
    public var year: Int
    public var month: Int
    public var day: Int

    public init(days: Int, year: Int, month: Int, day: Int) {
        self.days = days
        self.year = year
        self.month = month
        self.day = day
    }

    // Count calendar dates in a zone without daylight saving. Convert each
    // candidate back independently so a skipped hour never shifts later resets.
    private static let civil: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private var anchor: Date? {
        guard (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
              let date = Self.civil.date(from: DateComponents(year: year, month: month, day: day)),
              Self.civil.component(.day, from: date) == day else { return nil }
        return date
    }

    public var valid: Bool { Self.range.contains(days) && anchor != nil }

    fileprivate func bounds(_ date: Date, calendar: Calendar, reset: (DateComponents) -> Date?) -> (Date, Date)? {
        let civil = Self.civil
        let parts: Set<Calendar.Component> = [.year, .month, .day]
        guard Self.range.contains(days), let anchor,
              let today = civil.date(from: calendar.dateComponents(parts, from: date)),
              let delta = civil.dateComponents([.day], from: anchor, to: today).day else { return nil }
        // Swift's remainder can be negative before a future anchor.
        let offset = -((delta % days + days) % days)
        func edge(_ distance: Int) -> Date? {
            guard let target = civil.date(byAdding: .day, value: distance, to: today) else { return nil }
            return reset(civil.dateComponents(parts, from: target))
        }
        guard let candidate = edge(offset) else { return nil }
        if date < candidate {
            guard let previous = edge(offset - days) else { return nil }
            return (previous, candidate)
        }
        guard let next = edge(offset + days) else { return nil }
        return (candidate, next)
    }
}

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
        func reset(_ components: DateComponents) -> Date? {
            guard let day = calendar.date(from: components) else { return nil }
            if calendar.component(.day, from: day) != components.day {
                // In rare date-line transitions an entire local day can be skipped.
                return day
            }
            return calendar.date(bySettingHour: plan.hour, minute: plan.minute, second: 0, of: day,
                                 matchingPolicy: .nextTime, repeatedTimePolicy: .first)
        }

        if let fixed = plan.fixedReset {
            return fixed.bounds(date, calendar: calendar, reset: reset)
        }

        func reset(in month: Date) -> Date? {
            // Always start from the configured day so a February clamp is temporary.
            guard let days = calendar.range(of: .day, in: .month, for: month) else { return nil }
            var components = calendar.dateComponents([.year, .month], from: month)
            components.day = min(plan.day, days.count)
            return reset(components)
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
