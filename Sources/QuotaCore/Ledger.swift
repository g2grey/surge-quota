import Foundation

public enum LedgerError: Error, Equatable {
    case invalidPlan, invalidUsage, sampleRequired, invalidSample, invalidState, staleEdit, truncation(used: Int64)
}

/// In-memory only. The same resolution is used for preview, rate filtering and accounting.
public struct Ownership: Sendable {
    public private(set) var owners: [String: UUID] = [:]
    public private(set) var conflicts = Set<String>()
    public private(set) var unmatched = Set<String>()
    public private(set) var conflictedPlans = Set<UUID>()

    public static func isBuiltIn(_ name: String) -> Bool {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "", "DIRECT", "REJECT", "REJECT-TINYGIF", "REJECT-DROP", "REJECT-NO-DROP",
             "REJECT-IMG", "REJECT-200", "SUBSTITUTE", "SYSTEM": return true
        default: return false
        }
    }

    public init(plans: [Plan], nodes: [Node]) {
        let grouped = Dictionary(grouping: nodes, by: \.id)
        for (id, copies) in grouped {
            guard let first = copies.first, !id.isEmpty, !Self.isBuiltIn(first.name) else { continue }
            guard copies.allSatisfy({ $0.name == first.name }) else {
                conflicts.insert(id)
                continue
            }
            let manual = plans.filter { $0.nodeIDs.contains(id) }
            let matches = manual.isEmpty ? plans.filter { plan in
                plan.prefixes.contains { !$0.isEmpty && first.name.hasPrefix($0) } ||
                    copies.contains { !plan.groupIDs.isDisjoint(with: $0.groups.keys) }
            } : manual
            if matches.count > 1 {
                conflicts.insert(id)
                conflictedPlans.formUnion(matches.map(\.id))
            } else if let owner = matches.first {
                owners[id] = owner.id
            } else {
                unmatched.insert(id)
            }
        }
    }
}

private struct Baseline: Codable, Equatable, Sendable {
    let nodeID: String
    let total: Int64
}

private typealias Readings = [String: Baseline]

private extension Sample {
    func readings(for plans: [Plan]) throws -> (byPlan: [UUID: Readings], conflicts: Set<UUID>) {
        guard date.timeIntervalSinceReferenceDate.isFinite, unknown >= 0 else { throw LedgerError.invalidSample }
        let ownership = Ownership(plans: plans, nodes: nodes)
        var grouped: [UUID: Readings] = [:]
        for (key, counter) in counters {
            guard !key.isEmpty, !counter.nodeID.isEmpty, counter.total >= 0 else {
                throw LedgerError.invalidSample
            }
            guard let id = ownership.owners[counter.nodeID] else { continue }
            grouped[id, default: [:]][key] = Baseline(nodeID: counter.nodeID, total: counter.total)
        }
        return (grouped, ownership.conflictedPlans)
    }
}

public struct Account: Codable, Sendable {
    public fileprivate(set) var cycle: Cycle
    public fileprivate(set) var used: Int64 = 0
    public fileprivate(set) var sampledAt: Date?
    public fileprivate(set) var calibrated = false
    public fileprivate(set) var uncertain = false
    public fileprivate(set) var reason: UncertaintyReason?
    public fileprivate(set) var issueAt: Date?
    public fileprivate(set) var lastCalibratedAt: Date?
    public fileprivate(set) var grant: AutoGrant?
    public fileprivate(set) var checkedAt: Date?
    public fileprivate(set) var adjustedAt: Date?
    public fileprivate(set) var adjustment: Int64?
    fileprivate var priorUsageID: String?
    fileprivate var baseline: Readings = [:]
    fileprivate var sent = Set<Notice.Kind>()

    fileprivate init(cycle: Cycle) {
        self.cycle = cycle
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        cycle = try fields.decode(Cycle.self, forKey: .cycle)
        used = try fields.decode(Int64.self, forKey: .used)
        sampledAt = try fields.decodeIfPresent(Date.self, forKey: .sampledAt)
        calibrated = try fields.decode(Bool.self, forKey: .calibrated)
        uncertain = try fields.decode(Bool.self, forKey: .uncertain)
        reason = try fields.decodeIfPresent(UncertaintyReason.self, forKey: .reason)
        baseline = try fields.decode(Readings.self, forKey: .baseline)
        sent = try fields.decode(Set<Notice.Kind>.self, forKey: .sent)
        grant = try? fields.decode(AutoGrant.self, forKey: .grant)
        checkedAt = try? fields.decode(Date.self, forKey: .checkedAt)
        adjustedAt = try? fields.decode(Date.self, forKey: .adjustedAt)
        adjustment = try? fields.decode(Int64.self, forKey: .adjustment)
        priorUsageID = try? fields.decode(String.self, forKey: .priorUsageID)
        // These two annotations are optional. Never infer one from the latest sample.
        lastCalibratedAt = try? fields.decode(Date.self, forKey: .lastCalibratedAt)
        issueAt = try? fields.decode(Date.self, forKey: .issueAt)
        if !validCalibrationTime { lastCalibratedAt = nil }
        if !validIssueTime { issueAt = nil }
    }

    fileprivate var validCalibrationTime: Bool {
        guard let lastCalibratedAt else { return true }
        guard calibrated, let sampledAt else { return false }
        return cycle.start <= lastCalibratedAt && lastCalibratedAt <= sampledAt
    }

    fileprivate var validIssueTime: Bool {
        guard let issueAt else { return true }
        guard uncertain, reason == .counterGap || reason == .missedReset, let sampledAt else { return false }
        return (lastCalibratedAt ?? cycle.start) <= issueAt && issueAt <= sampledAt
    }

    fileprivate mutating func advance(
        _ readings: Readings, plan: Plan, date: Date, boundary: Date?, conflict: Bool, unknown: Bool, reminders: Reminders
    ) throws -> Notice? {
        guard date >= cycle.start, sampledAt.map({ date > $0 }) ?? true else { return nil }
        let previous = self
        if date >= cycle.end {
            let next = Cycle(plan: plan, at: date)
            guard next.end > next.start else { throw LedgerError.invalidState }
            self = Account(cycle: next)
            grant = previous.grant
            if let grant, previous.calibrated, previous.used > 0 {
                priorUsageID = grant.usageID(previous.used)
            }
            // A boundary timer for one plan cannot validate another plan's missed reset.
            // An initial account with no user-supplied reading stays uncalibrated.
            if previous.calibrated || previous.uncertain {
                calibrated = boundary == next.start && date.timeIntervalSince(next.start) < 30
                uncertain = !calibrated
                if uncertain { reason = .missedReset }
            }
        } else if calibrated {
            var gap = baseline.keys.contains { readings[$0] == nil }
            for (key, current) in readings {
                guard let old = baseline[key] else {
                    // A newly visible direction with no bytes has no history to lose.
                    if current.total != 0 || unknown { gap = true }
                    continue
                }
                guard old.nodeID == current.nodeID, current.total >= old.total else {
                    gap = true
                    continue
                }
                // Clamp before addition to avoid overflow even with very large totals.
                used += min(plan.quota - used, current.total - old.total)
            }
            if gap {
                uncertain = true
                reason = .counterGap
            }
        }
        // Advancing every baseline, including at the cap, prevents a later quota
        // increase from restoring excess bytes or charging a missing key twice.
        sampledAt = date
        baseline = readings
        if conflict && calibrated {
            uncertain = true
            reason = .counterGap
        }
        if uncertain, previous.cycle != cycle || !previous.uncertain ||
            (previous.reason != nil && previous.reason != reason) {
            issueAt = date
        }
        guard reminders.enabled, calibrated, !uncertain, previous.cycle == cycle,
              used > previous.used, let previousDate = previous.sampledAt else { return nil }
        let entered = triggers(plan.quota, date, reminders)
            .subtracting(previous.triggers(plan.quota, previousDate, reminders))
            .subtracting(sent)
        guard let kind = [Notice.Kind.empty, .low, .fast].first(where: entered.contains) else { return nil }
        sent.formUnion(entered)
        return Notice(planID: plan.id, kind: kind)
    }

    private func triggers(_ quota: Int64, _ date: Date, _ rules: Reminders) -> Set<Notice.Kind> {
        var result = Set<Notice.Kind>()
        if rules.empty, used == quota { result.insert(.empty) }
        let left = Decimal(quota - used)
        let total = Decimal(quota)
        if rules.low, left * 100 <= total * Decimal(rules.lowPercent) { result.insert(.low) }
        if rules.fast, pace(quota: quota, at: date, threshold: rules.fastPercent) == .fast { result.insert(.fast) }
        return result
    }

    /// Compare fractions by cross multiplication. Even 60% - 50% can round
    /// below a 10-point threshold in binary floating point.
    func pace(quota: Int64, at date: Date, threshold: Int) -> Pace {
        let duration = Decimal(cycle.end.timeIntervalSince(cycle.start))
        let secondsLeft = Decimal(cycle.end.timeIntervalSince(date))
        let difference = secondsLeft * Decimal(quota) - duration * Decimal(quota - used)
        let limit = Decimal(threshold) * Decimal(quota) * duration
        if 100 * difference >= limit { return .fast }
        guard 200 * difference >= limit,
              QuotaText.percent(cycle.remaining(at: date)) != QuotaText.percent(Double(quota - used) / Double(quota))
        else { return .normal }
        return .mild
    }
}

public struct CalibrationFeedback: Sendable, Equatable {
    public let planID: UUID
    public let message: String

    fileprivate init(plan: Plan, used: Int64, settled: Account?) {
        planID = plan.id
        let title = tr("已校准", "Calibrated")
        guard let settled else {
            message = title
            return
        }
        let delta = used - settled.used
        let label = settled.uncertain ? tr("较本机估算 ", "vs. local estimate ") : tr("修正 ", "Adjusted ")
        message = title + " · " + (delta == 0 ? "" : label) + Amount.difference(delta, in: plan.unit)
    }
}

public struct Ledger: Codable, Sendable {
    public var plans: [Plan] = []
    public private(set) var accounts: [UUID: Account] = [:]

    public init() {}

    @discardableResult
    public mutating func ingest(
        _ sample: Sample, boundary: Date? = nil, reminders: Reminders = Reminders()
    ) throws -> [Notice] {
        try settle(sample, boundary: boundary, reminders: reminders, muting: nil)
    }

    private mutating func settle(
        _ sample: Sample, boundary: Date?, reminders: Reminders, muting editedID: UUID?
    ) throws -> [Notice] {
        let grouped = try sample.readings(for: plans)
        var updated = accounts
        var notices: [Notice] = []
        for plan in plans {
            guard var account = accounts[plan.id], plan.quota > 0,
                  (0...plan.quota).contains(account.used) else { throw LedgerError.invalidState }
            if let notice = try account.advance(grouped.byPlan[plan.id] ?? [:], plan: plan, date: sample.date,
                                                boundary: boundary, conflict: grouped.conflicts.contains(plan.id),
                                                unknown: sample.unknown > 0,
                                                reminders: plan.id == editedID ? Reminders() : reminders) {
                notices.append(notice)
            }
            updated[plan.id] = account
        }
        accounts = updated
        return notices
    }

    /// A supplied used value is a deliberate calibration (including zero).
    /// Metadata edits without a sample leave existing counters untouched.
    @discardableResult
    public mutating func save(
        _ plan: Plan, used: Int64?, sample: Sample?, now: Date, reminders: Reminders = Reminders(),
        boundary: Date? = nil, allowTruncation: Bool = false
    ) throws -> [Notice] {
        try saveWithFeedback(plan, used: used, sample: sample, now: now, reminders: reminders,
                             boundary: boundary, allowTruncation: allowTruncation).notices
    }

    mutating func saveWithFeedback(
        _ plan: Plan, used: Int64?, sample: Sample?, now: Date, reminders: Reminders,
        boundary: Date?, allowTruncation: Bool
    ) throws -> (notices: [Notice], calibration: CalibrationFeedback?) {
        let reference = sample?.date ?? now
        let cycle = Cycle(plan: plan, at: reference)
        guard plan.quota > 0, !plan.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              cycle.end > cycle.start else { throw LedgerError.invalidPlan }
        if let used, !(0...plan.quota).contains(used) { throw LedgerError.invalidUsage }
        let oldPlan = plans.first { $0.id == plan.id }
        let remapped = oldPlan.map {
            $0.nodeIDs != plan.nodeIDs || $0.groupIDs != plan.groupIDs || $0.prefixes != plan.prefixes
        } ?? false
        let changingCap = accounts[plan.id]?.calibrated == true && oldPlan?.quota != plan.quota
        if sample == nil, used != nil || remapped || changingCap { throw LedgerError.sampleRequired }

        var draft = self
        var notices: [Notice] = []
        if let sample {
            guard !accounts.values.contains(where: { ($0.sampledAt ?? .distantPast) > sample.date }),
                  used == nil || Cycle(plan: plan, at: now) == cycle else { throw LedgerError.invalidSample }
            // Apply the old cap and ownership first. Mute the edited plan before
            // evaluating its thresholds so it doesn't consume its reminder budget.
            notices = try draft.settle(sample, boundary: boundary, reminders: reminders, muting: plan.id)
        }
        if let index = draft.plans.firstIndex(where: { $0.id == plan.id }) {
            draft.plans[index] = plan
        } else {
            draft.plans.append(plan)
        }
        var account = draft.accounts[plan.id] ?? Account(cycle: cycle)
        if Cycle(plan: plan, at: account.cycle.start) != account.cycle {
            let grant = account.grant
            account = Account(cycle: cycle)
            account.grant = grant
        }
        if remapped { account.grant = nil; account.priorUsageID = nil }
        guard account.used <= plan.quota || allowTruncation else { throw LedgerError.truncation(used: account.used) }
        var feedback: CalibrationFeedback?
        if let used {
            // Compare against the old rules settled at this very sample. A
            // rollover during settlement cannot establish a prior reference.
            let comparable = accounts[plan.id]?.cycle == cycle && account.calibrated && account.cycle == cycle
            feedback = CalibrationFeedback(plan: plan, used: used, settled: comparable ? account : nil)
            account.used = used
            account.calibrated = true
            account.uncertain = false
            account.reason = nil
            account.issueAt = nil
            account.lastCalibratedAt = sample?.date
        } else {
            account.used = min(plan.quota, account.used)
        }
        draft.accounts[plan.id] = account
        if let sample {
            let current = try sample.readings(for: draft.plans)
            // Rebinding one plan may move counters away from another plan.
            for id in draft.plans.map(\.id) {
                draft.accounts[id]?.baseline = current.byPlan[id] ?? [:]
                draft.accounts[id]?.sampledAt = sample.date
            }
        }
        try draft.validate()
        self = draft
        return (notices, feedback)
    }

    /// Touch only this account. No other plan loses a reminder, a reset boundary or a delta.
    mutating func finishAutomatic(_ reading: AutomaticReading, now: Date) throws -> AdjustmentRules.Action {
        let id = reading.id
        let sample = reading.sample
        guard let plan = plans.first(where: { $0.id == id }), var account = accounts[id],
              account.grant == reading.grant, reading.grant.matches(plan),
              account.calibrated, !account.uncertain, let last = account.sampledAt,
              last <= sample.date, reading.update <= reading.checked, reading.checked <= sample.date,
              sample.date <= now, reading.expiry.map({ $0 > now }) ?? true,
              AdjustmentRules.eligible(reading.update, cycle: account.cycle, now: now, calibrated: account.lastCalibratedAt),
              account.cycle == Cycle(plan: plan, at: now),
              (0...plan.quota).contains(reading.local), (0...plan.quota).contains(reading.provider),
              (reading.provider...plan.quota).contains(reading.advanced) else { throw LedgerError.staleEdit }
        // The response may be the first observation of a direction at zero.
        // Do not skip that baseline, or rewind over an intervening regular sample.
        if last < reading.checked {
            let anchor = try reading.anchor.readings(for: plans)
            _ = try account.advance(anchor.byPlan[id] ?? [:], plan: plan, date: reading.checked,
                                    boundary: nil, conflict: anchor.conflicts.contains(id),
                                    unknown: reading.anchor.unknown > 0, reminders: Reminders())
            guard !account.uncertain, account.used == reading.local else { throw LedgerError.staleEdit }
        }
        let owners = Ownership(plans: plans, nodes: sample.nodes)
        let members = Ownership(plans: [plan], nodes: sample.nodes).owners.keys
        guard !members.isEmpty, members.allSatisfy({ owners.owners[$0] == id }) else { throw LedgerError.staleEdit }
        let data = try sample.readings(for: plans)
        let current = data.byPlan[id] ?? [:]
        _ = try account.advance(current, plan: plan, date: sample.date, boundary: nil,
                                conflict: data.conflicts.contains(id), unknown: sample.unknown > 0, reminders: Reminders())
        guard !account.uncertain, account.sampledAt == sample.date, account.used >= reading.local,
              account.baseline == current else { throw LedgerError.staleEdit }
        let stale = account.priorUsageID == reading.grant.usageID(reading.provider)
        var action = AdjustmentRules(quota: plan.quota).compare(reading.local, reading.provider, suspicious: stale)
        account.checkedAt = reading.checked
        if case .increase(let delta) = action {
            if reading.advanced == plan.quota || account.used == plan.quota {
                action = .review
            } else {
                guard reading.advanced - account.used == delta else { throw LedgerError.staleEdit }
                account.used = reading.advanced
                account.lastCalibratedAt = sample.date
                account.adjustedAt = sample.date
                account.adjustment = delta
            }
        }
        if case .increase = action { accounts[id] = account }
        else { accounts[id]?.checkedAt = reading.checked }
        return action
    }

    mutating func authorize(_ id: UUID, grant: AutoGrant?) throws {
        guard accounts[id] != nil else { throw LedgerError.staleEdit }
        accounts[id]?.grant = grant
        accounts[id]?.priorUsageID = nil
    }

    public mutating func remove(_ id: UUID) {
        plans.removeAll { $0.id == id }
        accounts.removeValue(forKey: id)
    }

    public func validate() throws {
        guard plans.count == accounts.count, Set(plans.map(\.id)) == Set(accounts.keys) else {
            throw LedgerError.invalidState
        }
        var keys = Set<String>()
        for plan in plans {
            guard plan.quota > 0, !plan.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  plan.appearance?.valid != false,
                  let account = accounts[plan.id], (0...plan.quota).contains(account.used),
                  account.calibrated ? account.sampledAt != nil : account.used == 0,
                  (account.uncertain || account.reason == nil), account.reason != .conflict,
                  account.validIssueTime, account.validCalibrationTime,
                  account.cycle.start < account.cycle.end,
                  Cycle(plan: plan, at: account.cycle.start) == account.cycle else {
                throw LedgerError.invalidState
            }
            if let date = account.sampledAt, !(account.cycle.start..<account.cycle.end).contains(date) {
                throw LedgerError.invalidState
            }
            for (key, reading) in account.baseline {
                guard !key.isEmpty, !reading.nodeID.isEmpty, reading.total >= 0, keys.insert(key).inserted else {
                    throw LedgerError.invalidState
                }
            }
        }
    }
}
