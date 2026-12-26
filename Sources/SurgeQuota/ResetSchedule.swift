import Foundation

/// Track the actual reset instants, not just the oldest account in storage.
/// Only the next successful sample can use a reset delayed by a busy sampler.
struct ResetSchedule {
    private var edges: Set<Date>
    private var wake = Date.distantPast
    private var deferred: Date?

    init(edges: Set<Date> = []) { self.edges = edges }

    mutating func update(edges: Set<Date>) {
        self.edges = edges.filter { $0 > wake }
        if let deferred, !self.edges.contains(deferred) { self.deferred = nil }
    }

    mutating func woke(at now: Date) {
        wake = now
        deferred = nil
        update(edges: edges)
    }

    func delay(at now: Date, normal: TimeInterval, retrying: Bool) -> TimeInterval {
        let next = edges.lazy.filter { !retrying || $0 > now }.min()
        guard let next else { return normal }
        return min(normal, max(0.05, next.timeIntervalSince(now)))
    }

    func boundary(started: Date, sampled: Date) -> Date? {
        edges.filter { edge in
            guard sampled >= edge, sampled.timeIntervalSince(edge) < 30 else { return false }
            let reference = started >= edge ? started : sampled
            return reference.timeIntervalSince(edge) <= 3 || edge == deferred
        }.max()
    }

    /// The timestamp comes from the raw counters. Resolving names, saving or
    /// reading speed can still occupy the sampler when a reset timer is due.
    mutating func finished(sampled: Date, at now: Date) {
        deferred = edges.filter { sampled < $0 && $0 <= now && now.timeIntervalSince($0) < 30 }.max()
    }

    mutating func failed() { deferred = nil }
}
