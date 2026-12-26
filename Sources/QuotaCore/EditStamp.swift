import Foundation

/// Capture once when opening a draft. Ordinary samples do not invalidate it.
public struct EditStamp: Sendable, Equatable {
    let id: UUID
    let version: Int
    let openedAt: Date
    let cycle: Cycle

    public init(plan: Plan, version: Int, now: Date) {
        id = plan.id
        self.version = version
        openedAt = now
        cycle = Cycle(plan: plan, at: now)
    }

    public func matches(_ plan: Plan, version: Int, now: Date) -> Bool {
        id == plan.id && self.version == version && cycle == Cycle(plan: plan, at: now)
    }
}
