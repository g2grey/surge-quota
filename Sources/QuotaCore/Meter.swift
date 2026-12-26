import Foundation

public enum UncertaintyReason: String, Codable, Sendable {
    case counterGap, missedReset, conflict
}

public enum Pace: Sendable, Equatable {
    case normal, mild, fast
}

public struct Meter: Identifiable, Sendable {
    public var id: UUID { plan.id }
    public let plan: Plan
    public let used: Int64?
    public let ratio: Double?
    public let time: Double
    public let end: Date
    public let uncertain: Bool
    public let reason: UncertaintyReason?
    public let sampled: Date?
    public let issueAt: Date?
    public let lastCalibratedAt: Date?
    public let pace: Pace
    private let secondsLeft: TimeInterval

    public var relativeReset: String {
        guard secondsLeft.isFinite, secondsLeft > 0 else { return "—" }
        for (duration, zh, en) in [(86_400.0, "天", "day"), (3_600.0, "小时", "hour"), (60.0, "分钟", "minute")]
            where secondsLeft >= duration {
            let count = Int(secondsLeft / duration)
            return tr("\(count) \(zh)后重置", "Resets in \(count) \(en)\(count == 1 ? "" : "s")")
        }
        return tr("不足 1 分钟后重置", "Resets in under 1 minute")
    }

    public var budget: String? {
        guard !uncertain, let used, used < plan.quota, secondsLeft > 0 else { return nil }
        let bytes = plan.quota - used
        guard secondsLeft >= 86_400 else {
            let balance = Amount.display(bytes, in: plan.unit)
            return tr("重置前可用 \(balance)", "\(balance) until reset")
        }
        let daily = Decimal(bytes) * 86_400 / Decimal(secondsLeft)
        let amount = "\(Amount.volume(daily, in: plan.unit)) \(plan.unit.rawValue)"
        return tr("日均可用 \(amount)", "\(amount) per day")
    }

    public init(plan: Plan, state: AppState, now: Date, conflict: Bool = false) {
        self.plan = plan
        let cycle = Cycle(plan: plan, at: now)
        time = cycle.remaining(at: now)
        end = cycle.end
        secondsLeft = cycle.end.timeIntervalSince(now)
        let account = state.ledger.accounts[plan.id]
        let current = account?.cycle == cycle
        let expired = account?.calibrated == true && !current
        uncertain = conflict || expired || account?.uncertain == true
        reason = conflict ? .conflict : expired ? .missedReset : account?.reason
        sampled = account?.sampledAt
        issueAt = current && !conflict ? account?.issueAt : nil
        lastCalibratedAt = current ? account?.lastCalibratedAt : nil
        if let account, current && account.calibrated && plan.quota > 0 {
            used = account.used
            ratio = Double(plan.quota - account.used) / Double(plan.quota)
            pace = uncertain || account.used >= plan.quota ? .normal :
                account.pace(quota: plan.quota, at: now, threshold: state.options.reminders.fastPercent)
        } else {
            used = nil
            ratio = nil
            pace = .normal
        }
    }
}
