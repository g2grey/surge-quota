import Foundation

public struct Meter: Identifiable, Sendable {
    public var id: UUID { plan.id }
    public let plan: Plan
    public let used: Int64?
    public let ratio: Double?
    public let time: Double
    public let end: Date
    public let uncertain: Bool
    public let sampled: Date?

    public init(plan: Plan, state: AppState, now: Date) {
        self.plan = plan
        let cycle = Cycle(plan: plan, at: now)
        time = cycle.remaining(at: now)
        end = cycle.end
        let account = state.ledger.accounts[plan.id]
        let current = account?.cycle == cycle
        uncertain = account?.uncertain == true || (account?.calibrated == true && !current)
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
