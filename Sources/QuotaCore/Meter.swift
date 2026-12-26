import Foundation

public enum UncertaintyReason: String, Codable, Sendable {
    case counterGap, missedReset, conflict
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

    public init(plan: Plan, state: AppState, now: Date, conflict: Bool = false) {
        self.plan = plan
        let cycle = Cycle(plan: plan, at: now)
        time = cycle.remaining(at: now)
        end = cycle.end
        let account = state.ledger.accounts[plan.id]
        let current = account?.cycle == cycle
        let expired = account?.calibrated == true && !current
        uncertain = conflict || expired || account?.uncertain == true
        reason = conflict ? .conflict : expired ? .missedReset : account?.reason
        sampled = account?.sampledAt
        if let account, current && account.calibrated && plan.quota > 0 {
            used = account.used
            ratio = Double(plan.quota - account.used) / Double(plan.quota)
        } else {
            used = nil
            ratio = nil
        }
    }
}
