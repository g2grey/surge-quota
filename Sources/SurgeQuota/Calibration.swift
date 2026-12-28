import Foundation
import QuotaCore
import QuotaSurge

/// One active preview, with no profile data or raw node names. Observe intermediate
/// samples too: a counter can reset and grow past its prior value before confirmation.
struct UsageProgress {
    let plan: Plan
    private let cycle: Cycle
    private let members: Set<String>
    private var counters: [String: Counter]
    private var last: Date
    private(set) var used: Int64

    init(plan: Plan, plans: [Plan], used: Int64, anchor: Sample) throws {
        self.plan = plan
        cycle = Cycle(plan: plan, at: anchor.date)
        members = try Self.members(plan, in: plans, sample: anchor)
        let ids = members
        counters = anchor.counters.filter { ids.contains($0.value.nodeID) }
        last = anchor.date
        self.used = used
    }

    private static func members(_ plan: Plan, in plans: [Plan], sample: Sample) throws -> Set<String> {
        let ids = Set(Ownership(plans: [plan], nodes: sample.nodes).owners.keys)
        let owners = Ownership(plans: plans, nodes: sample.nodes).owners
        guard !ids.isEmpty, ids.allSatisfy({ owners[$0] == plan.id }) else { throw ImportError.conflict }
        return ids
    }

    mutating func observe(_ sample: Sample, plans: [Plan]) throws {
        guard sample.date >= last, Cycle(plan: plan, at: sample.date) == cycle else { throw ImportError.changedSource }
        guard try Self.members(plan, in: plans, sample: sample) == members else { throw ImportError.conflict }
        let next = sample.counters.filter { members.contains($0.value.nodeID) }
        guard next.count == counters.count else { throw ImportError.changedSource }
        var total = used
        for (key, counter) in next {
            guard let prior = counters[key], prior.nodeID == counter.nodeID, counter.total >= prior.total
            else { throw ImportError.changedSource }
            total += min(plan.quota - total, counter.total - prior.total)
        }
        used = total
        counters = next
        last = sample.date
    }
}

struct ProviderCheck {
    let source: ProviderSource
    let stamp: EditStamp
    var expiresAt: Date?
    var progress: UsageProgress?
}

/// Short-lived optimistic concurrency checks, not an identity or access credential.
/// A committed save changes the plan's edit version, invalidating all its tickets.
struct CalibrationTickets {
    private struct Ticket {
        let token = UUID().uuidString
        let stamp: EditStamp
        let issued: Date
        let deadline = ContinuousClock.now + .seconds(120)
    }
    private var recent: [Ticket] = []

    mutating func issue(_ state: AppState, versions: [UUID:Int], now: Date) -> [UUID:String] {
        guard state.options.cliWrite else { return [:] }
        let plans = state.ledger.plans
        var tokens = [UUID:String]()
        for plan in plans {
            let stamp = EditStamp(plan: plan, version: versions[plan.id, default: 0], now: now)
            let ticket = Ticket(stamp: stamp, issued: now)
            recent.append(ticket)
            tokens[plan.id] = ticket.token
        }
        recent = Array(recent.suffix(max(64, plans.count)))
        return tokens
    }

    func lookup(_ key: String, plan: Plan, version: Int, now: Date) -> EditStamp? {
        guard let ticket = recent.first(where: { $0.token == key }),
              ticket.deadline > .now, (0..<120).contains(now.timeIntervalSince(ticket.issued)),
              ticket.stamp.matches(plan, version: version, now: now) else { return nil }
        return ticket.stamp
    }
}
