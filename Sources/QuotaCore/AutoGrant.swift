import Foundation

public struct AutoGrant: Codable, Equatable, Sendable {
    public let resource: String
    public let binding: String
    public let token: UUID

    public init(resource: String, groups: Set<String>) {
        self.resource = resource
        binding = Self.binding(resource, groups)
        token = UUID()
    }

    public static func binding(_ resource: String, _ groups: Set<String>) -> String {
        opaqueID(([resource] + groups.sorted()).joined(separator: "\u{0}"))
    }

    public func matches(_ plan: Plan) -> Bool {
        !plan.groupIDs.isEmpty && plan.nodeIDs.isEmpty && plan.prefixes.isEmpty &&
        binding == Self.binding(resource, plan.groupIDs)
    }

    func usageID(_ used: Int64) -> String { opaqueID("\(token.uuidString):\(used)") }
}

/// Only the ledger can grant consent. This file can veto a request, never enable one.
private struct Reservations: Codable {
    struct Cursor: Codable {
        let grant: AutoGrant
        var seen: Date
    }
    static let filename = "auto-calibration.json"
    var cursors = [UUID: Cursor]()
    var attempts = [String: Date]()

    mutating func prune(_ state: AppState, now: Date) {
        let live = Set(state.ledger.accounts.values.compactMap { $0.grant?.token })
        cursors = cursors.filter { live.contains($0.key) }
        // A late observation still has to be compared to the last actual request.
        // Unrelated consent changes must not erase that reference time.
        let active = Set(cursors.values.map { $0.grant.resource })
        attempts = attempts.filter { active.contains($0.key) || now.timeIntervalSince($0.value) < 86_400 }
    }

    static func load(_ file: StateFile) throws -> Self {
        guard let record = try file.read(Self.self, from: filename) else { throw StorageError.invalid }
        guard record.cursors.allSatisfy({ $0.key == $0.value.grant.token && $0.value.seen.timeIntervalSince1970 > 0 }),
              record.attempts.allSatisfy({ $0.key.count == 64 && $0.value.timeIntervalSince1970 > 0 })
        else { throw StorageError.invalid }
        return record
    }
}

extension Journal {
    func establish(_ grant: AutoGrant, baseline: Date, now: Date) throws {
        var records = try file.read(Reservations.self, from: Reservations.filename) ?? Reservations()
        records.prune(current().state, now: now)
        records.cursors[grant.token] = .init(grant: grant, seen: baseline)
        try file.write(records, to: Reservations.filename)
    }

    func prune(now: Date) throws {
        var records = try Reservations.load(file)
        records.prune(current().state, now: now)
        try file.write(records, to: Reservations.filename)
    }

    /// Preflight consumes only rejected events. A busy editor can defer a qualifying event.
    /// Recheck under the same journal actor immediately before the single GET.
    public func reserve(id: UUID, grant: AutoGrant, update: Date, now: Date, stamp: EditStamp,
                        preflight: Bool = false) throws -> Bool {
        try Task.checkCancellation()
        let snapshot = current()
        guard let plan = snapshot.state.ledger.plans.first(where: { $0.id == id }),
              let account = snapshot.state.ledger.accounts[id], account.grant == grant, grant.matches(plan),
              stamp.matches(plan, version: snapshot.editVersions[id, default: 0], now: now),
              account.cycle == Cycle(plan: plan, at: now), account.calibrated, !account.uncertain,
              let sampled = account.sampledAt, sampled <= now, update <= now else { return false }
        var records = try Reservations.load(file)
        guard var cursor = records.cursors[grant.token], cursor.grant == grant else { throw StorageError.invalid }
        guard update > cursor.seen else { return false }
        let allowed = AdjustmentRules.eligible(update, cycle: account.cycle, now: now, calibrated: account.lastCalibratedAt)
            && (records.attempts[grant.resource].map { update.timeIntervalSince($0) >= 86_400 } ?? true)
        if preflight && allowed { return true }
        cursor.seen = update
        records.cursors[grant.token] = cursor
        if allowed { records.attempts[grant.resource] = now }
        try file.write(records, to: Reservations.filename)
        return allowed
    }

    func reserved(_ grant: AutoGrant, update: Date) throws -> Bool {
        let records = try Reservations.load(file)
        let cursor = records.cursors[grant.token]
        return cursor?.grant == grant && cursor?.seen == update && records.attempts[grant.resource] != nil
    }
}
