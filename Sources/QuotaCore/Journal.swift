import Foundation

public struct Snapshot: Sendable {
    public let state: AppState
    public let revision: Int
    public let editVersions: [UUID: Int]
    public let notices: [Notice]
    public var calibration: CalibrationFeedback?
    public var action: AdjustmentRules.Action?
}

public enum Edit: Sendable {
    case save(Plan, Int64?, Sample?)
    case addPlans([ImportSelection], Sample)
    case delete(UUID)
    case order([UUID])
    case setPinned(UUID, Bool)
    case options(Options)
    case clearAppearances
    case automatic(AutomaticReading)
    case authorize(UUID, AutoGrant?, Date?)
}

/// All disk IO and read-modify-write operations are run serially off the UI actor.
/// Callers obtain a revision before starting an async query; a committed edit
/// invalidates every earlier query, even if that process exits successfully.
public actor Journal {
    let file: StateFile
    private var state: AppState
    private var revision = 0
    private var editVersions: [UUID: Int] = [:]
    private var dirty = false
    private var lastWrite = ContinuousClock.now

    public init(file: StateFile) throws {
        self.file = file
        var initial = try file.load()
        initial.options.syncThemeSlots(initial.ledger.plans)
        state = initial
    }

    public func current() -> Snapshot {
        Snapshot(state: state, revision: revision, editVersions: editVersions, notices: [])
    }

    public func edit(_ change: Edit, now: Date, stamp: EditStamp? = nil,
                     boundary: Date? = nil, allowTruncation: Bool = false) throws -> Snapshot {
        try Task.checkCancellation()
        var next = state
        var notices: [Notice] = []
        var calibration: CalibrationFeedback?
        var action: AdjustmentRules.Action?
        switch change {
        case let .save(plan, used, sample):
            if let stamp {
                guard let current = state.ledger.plans.first(where: { $0.id == plan.id }),
                      stamp.matches(current, version: editVersions[plan.id, default: 0], now: now),
                      used == nil || Cycle(plan: plan, at: stamp.openedAt) == Cycle(plan: plan, at: now)
                else { throw LedgerError.staleEdit }
            } else if state.ledger.accounts[plan.id] != nil {
                throw LedgerError.staleEdit
            }
            (notices, calibration) = try next.ledger.saveWithFeedback(
                plan, used: used, sample: sample, now: now, reminders: state.options.reminders,
                boundary: boundary, allowTruncation: allowTruncation
            )
        case let .addPlans(items, sample):
            notices = try next.ledger.addPlans(items, sample: sample, now: now,
                                              reminders: state.options.reminders, boundary: boundary)
        case let .automatic(reading):
            guard let plan = state.ledger.plans.first(where: { $0.id == reading.id }),
                  stamp?.matches(plan, version: editVersions[reading.id, default: 0], now: now) == true,
                  try reserved(reading.grant, update: reading.update) else { throw LedgerError.staleEdit }
            action = try next.ledger.finishAutomatic(reading, now: now)
        case let .authorize(id, grant, baseline):
            if let grant {
                guard let plan = state.ledger.plans.first(where: { $0.id == id }),
                      let account = state.ledger.accounts[id], account.grant == nil,
                      stamp?.matches(plan, version: editVersions[id, default: 0], now: now) == true,
                      account.calibrated, !account.uncertain, account.cycle == Cycle(plan: plan, at: now),
                      grant.matches(plan), let baseline, baseline.timeIntervalSince1970 > 0, baseline <= now
                else { throw LedgerError.staleEdit }
                try establish(grant, baseline: baseline, now: now)
            }
            try next.ledger.authorize(id, grant: grant)
        case let .delete(id):
            next.ledger.remove(id)
        case let .order(order):
            let plans = next.ledger.plans
            guard order.count == plans.count, Set(order) == Set(plans.map(\.id)) else {
                throw StorageError.invalid
            }
            next.ledger.plans = order.compactMap { id in plans.first { $0.id == id } }
        case let .setPinned(id, pinned):
            guard let index = next.ledger.plans.firstIndex(where: { $0.id == id }) else {
                throw LedgerError.staleEdit
            }
            next.ledger.plans[index].pinned = pinned
        case .clearAppearances:
            for index in next.ledger.plans.indices {
                next.ledger.plans[index].appearance = nil
            }
        case let .options(options):
            next.options = options
        }
        next.options.syncThemeSlots(next.ledger.plans)
        try Task.checkCancellation()
        try persist(next)
        let revoked = state.ledger.accounts.contains { id, account in
            account.grant != nil && account.grant != next.ledger.accounts[id]?.grant
        }
        state = next
        if revoked { try? prune(now: now) }
        revision += 1
        switch change {
        case let .save(plan, _, _): editVersions[plan.id] = revision
        case let .addPlans(items, _):
            for item in items { editVersions[item.plan.id] = revision }
        case let .delete(id): editVersions[id] = nil
        case .clearAppearances:
            for plan in next.ledger.plans { editVersions[plan.id] = revision }
        case let .automatic(reading):
            if case .increase = action { editVersions[reading.id] = revision }
        case .order, .setPinned, .options, .authorize: break
        }
        return Snapshot(state: state, revision: revision, editVersions: editVersions, notices: notices,
                        calibration: calibration, action: action)
    }

    public func record(_ sample: Sample, revision expected: Int, boundary: Date?) throws -> Snapshot? {
        guard revision == expected, !Task.isCancelled else { return nil }
        var next = state
        let events = try next.ledger.ingest(sample, boundary: boundary, reminders: state.options.reminders)
        let rolled = state.ledger.accounts.contains { id, account in next.ledger.accounts[id]?.cycle != account.cycle }
        if !next.ledger.plans.isEmpty {
            if rolled || !events.isEmpty || lastWrite.duration(to: .now) >= .seconds(60) {
                try persist(next)
            } else {
                dirty = true
            }
        }
        state = next
        revision += 1
        return Snapshot(state: state, revision: revision, editVersions: editVersions, notices: events)
    }

    public func flush() throws {
        if dirty { try persist(state) }
    }

    private func persist(_ next: AppState) throws {
        do { try file.save(next) }
        catch { throw StorageError.writeFailed }
        lastWrite = .now
        dirty = false
    }
}
