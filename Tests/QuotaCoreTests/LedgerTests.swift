import Foundation
import XCTest
@testable import QuotaCore

final class LedgerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_705_320_000) // 2024-01-15 12:00 UTC

    private func makePlan(_ name: String = "North", day: Int = 1, cap: Int64 = 1_000) -> Plan {
        var plan = Plan()
        plan.name = name
        plan.prefixes = [name]
        plan.day = day
        plan.quota = cap
        plan.timeZone = "UTC"
        return plan
    }

    private func sample(_ seconds: TimeInterval, _ values: [String: Int64]) -> Sample {
        let nodes = [
            Node(id: "n", name: "North [A]", groups: ["mix": "Combined", "a": "Primary"]),
            Node(id: "s", name: "South [A]"),
            Node(id: "d", name: "DIRECT"),
            Node(id: "u", name: "Other")
        ]
        let counters = values.map { key, value in
            let nodeID = ["south": "s", "direct": "d", "other": "u"][key] ?? "n"
            return (key, Counter(nodeID: nodeID, total: value))
        }
        return Sample(date: now.addingTimeInterval(seconds), nodes: nodes, counters: Dictionary(uniqueKeysWithValues: counters))
    }

    func testIssueAndCalibrationTimesTrackTransitionsOnly() throws {
        var state = AppState()
        var p = makePlan()
        let initial = sample(0, ["in": 100])
        try state.ledger.save(p, used: 990, sample: initial, now: now.addingTimeInterval(1))
        let firstGap = sample(2, ["in": 90])
        try state.ledger.ingest(firstGap)
        let again = sample(4, ["in": 2])
        try state.ledger.ingest(again)
        p.name = "Renamed"
        try state.ledger.save(p, used: nil, sample: nil, now: again.date)
        let meter = Meter(plan: p, state: state, now: again.date)
        XCTAssertEqual(meter.issueAt, firstGap.date)
        XCTAssertEqual(meter.lastCalibratedAt, initial.date)
        XCTAssertNil(meter.budget)
        XCTAssertEqual(meter.pace, .normal)
        XCTAssertNil(Meter(plan: p, state: state, now: again.date, conflict: true).issueAt)
        XCTAssertNil(Meter(plan: p, state: state, now: meter.end).issueAt)
        let missed = Sample(date: meter.end.addingTimeInterval(33), nodes: [], counters: [:])
        try state.ledger.ingest(missed)
        let after = Meter(plan: p, state: state, now: missed.date)
        XCTAssertEqual(after.reason, .missedReset)
        XCTAssertEqual(after.issueAt, missed.date)
        XCTAssertNil(after.lastCalibratedAt)
        XCTAssertNil(after.budget)
        let fixed = Sample(date: missed.date.addingTimeInterval(10), nodes: [], counters: [:])
        try state.ledger.save(p, used: 0, sample: fixed, now: fixed.date)
        XCTAssertNil(state.ledger.accounts[p.id]?.issueAt)
        XCTAssertEqual(state.ledger.accounts[p.id]?.lastCalibratedAt, fixed.date)
        try state.ledger.ingest(Sample(date: after.end, nodes: [], counters: [:]), boundary: after.end)
        XCTAssertNil(state.ledger.accounts[p.id]?.lastCalibratedAt)
        XCTAssertEqual(state.ledger.accounts[p.id]?.calibrated, true)
        state.ledger.remove(p.id)
        XCTAssertNil(state.ledger.accounts[p.id])
    }

    func testLegacyOrInvalidTimestampsAreUnknownAndDoNotWeakenCoreValidation() throws {
        let p = makePlan()
        var ledger = Ledger()
        try ledger.save(p, used: 8, sample: sample(0, ["in": 100]), now: now)
        try ledger.ingest(sample(1, ["in": 1]))
        let data = try JSONEncoder().encode(XCTUnwrap(ledger.accounts[p.id]))
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        func read() throws -> Account {
            try JSONDecoder().decode(Account.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        XCTAssertEqual(try read().issueAt, now.addingTimeInterval(1))
        XCTAssertEqual(try read().lastCalibratedAt, now)
        for bad in ["invalid", 0, now.addingTimeInterval(2).timeIntervalSinceReferenceDate] as [Any] {
            fields["issueAt"] = bad
            fields["lastCalibratedAt"] = bad
            XCTAssertNil(try read().issueAt)
            XCTAssertNil(try read().lastCalibratedAt)
        }
        fields["issueAt"] = nil
        fields["lastCalibratedAt"] = nil
        let account = try read()
        XCTAssertTrue(account.uncertain)
        XCTAssertNil(account.issueAt)
        let legacy = try JSONEncoder().encode([p.id: account])
        let plans = try JSONEncoder().encode([p])
        let object = ["plans": try JSONSerialization.jsonObject(with: plans),
                      "accounts": try JSONSerialization.jsonObject(with: legacy)]
        var restored = try JSONDecoder().decode(Ledger.self, from: JSONSerialization.data(withJSONObject: object))
        try restored.validate()
        try restored.ingest(sample(2, ["in": 0]))
        try restored.ingest(sample(3, ["in": 4]))
        XCTAssertNil(restored.accounts[p.id]?.issueAt)
        XCTAssertNil(restored.accounts[p.id]?.lastCalibratedAt)
        XCTAssertEqual(restored.accounts[p.id]?.used, 12)
        fields["used"] = "invalid"
        XCTAssertThrowsError(try read())
    }

    func testImportSetsCalibrationTimeOnlyForExplicitReading() throws {
        var a = makePlan()
        a.prefixes = []
        a.groupIDs = ["a"]
        var b = makePlan("South")
        b.prefixes = []
        b.nodeIDs = ["s"]
        var ledger = Ledger()
        _ = try ledger.addPlans([ImportSelection(plan: a, used: 0),
                                 ImportSelection(plan: b, used: nil, confirmedNameMatch: true)],
                                sample: sample(0, [:]), now: now.addingTimeInterval(1), reminders: Reminders())
        XCTAssertEqual(ledger.accounts[a.id]?.lastCalibratedAt, now)
        XCTAssertNil(ledger.accounts[b.id]?.lastCalibratedAt)
        a.day = 11
        try ledger.save(a, used: nil, sample: nil, now: now)
        XCTAssertNil(ledger.accounts[a.id]?.lastCalibratedAt)
    }

    func testMildNeverNotifiesAndExhaustionStillCountsForTheFastOnlyRule() throws {
        let plan = makePlan(cap: 10_000)
        let cycle = Cycle(plan: plan, at: now)
        var rules = Reminders()
        rules.enabled = true
        rules.low = false
        rules.empty = false
        var ledger = Ledger()
        let at = cycle.start.addingTimeInterval(cycle.end.timeIntervalSince(cycle.start) * 0.4)
        let offset = at.timeIntervalSince(now)
        try ledger.save(plan, used: 4_000, sample: sample(offset - 1, ["in": 0]), now: at)
        XCTAssertEqual(try ledger.ingest(sample(offset, ["in": 500]), reminders: rules), [])
        XCTAssertEqual(try ledger.ingest(sample(offset + 1, ["in": 6_000]), reminders: rules),
                       [Notice(planID: plan.id, kind: .fast)])
    }

    func testOwnershipDeduplicationConflictsAndExplicitSelection() throws {
        var a = makePlan()
        a.groupIDs = ["mix", "a"]
        a.nodeIDs = ["d"]
        let nodes = sample(0, [:]).nodes
        var b = makePlan("South")
        var ownership = Ownership(plans: [a, b], nodes: nodes + nodes)
        XCTAssertEqual(ownership.owners, ["n": a.id, "s": b.id])
        XCTAssertTrue(ownership.conflicts.isEmpty)
        XCTAssertEqual(ownership.unmatched, ["u"])
        b.groupIDs = ["mix"]
        ownership = Ownership(plans: [a, b], nodes: nodes)
        XCTAssertEqual(ownership.conflicts, ["n"])
        XCTAssertNil(ownership.owners["n"])
        b.nodeIDs = ["n"]
        XCTAssertEqual(Ownership(plans: [a, b], nodes: nodes).owners["n"], b.id)
        a.nodeIDs.insert("n")
        XCTAssertEqual(Ownership(plans: [a, b], nodes: nodes).conflicts, ["n"])
    }

    func testBuiltInAndMisleadingNodeLabels() {
        var plan = makePlan()
        plan.nodeIDs = ["system", "reject", "ambiguous"]
        let candidates = [
            Node(id: "system", name: "SYSTEM"),
            Node(id: "reject", name: "REJECT-DROP"),
            Node(id: "ambiguous", name: "North"),
            Node(id: "ambiguous", name: "South")
        ]
        let match = Ownership(plans: [plan], nodes: candidates)
        XCTAssertTrue(match.owners.isEmpty)
        XCTAssertEqual(match.conflicts, ["ambiguous"])
    }

    func testConflictsNeverCountAndOtherNodesKeepAdvancing() throws {
        var ledger = Ledger()
        var a = makePlan()
        var b = makePlan("South")
        a.groupIDs.insert("mix")
        b.groupIDs.insert("mix")
        let initial = sample(0, ["in": 1, "south": 1, "direct": 1, "other": 1])
        try ledger.save(a, used: 10, sample: initial, now: now)
        try ledger.save(b, used: 20, sample: initial, now: now)
        _ = try ledger.ingest(sample(20, ["in": 40, "south": 6, "direct": 70, "other": 50]))
        XCTAssertEqual(ledger.accounts[a.id]?.used, 10)
        XCTAssertEqual(ledger.accounts[b.id]?.used, 25)
    }

    func testConflictsSuppressRemindersOnlyForInvolvedPlans() throws {
        var rules = Reminders()
        rules.enabled = true
        var ledger = Ledger()
        let a = makePlan(cap: 100)
        var b = makePlan("South", cap: 100)
        b.groupIDs.insert("mix")
        let c = makePlan("Other", cap: 100)
        for plan in [a, b, c] {
            try ledger.save(plan, used: 10, sample: sample(0, ["in": 10, "south": 10, "other": 10]), now: now)
        }
        let notices = try ledger.ingest(sample(10, ["in": 100, "south": 100, "other": 100]), reminders: rules)
        XCTAssertEqual(notices, [Notice(planID: c.id, kind: .empty)])
        XCTAssertEqual(ledger.accounts[b.id]?.used, 100)
        XCTAssertEqual(ledger.accounts[b.id]?.uncertain, true)
        XCTAssertEqual(ledger.accounts[c.id]?.uncertain, false)
    }

    func testReassigningSettlesOldRuleBeforeChangingOwner() throws {
        var ledger = Ledger()
        let a = makePlan()
        var b = makePlan("South")
        try ledger.save(a, used: 10, sample: sample(0, ["in": 100]), now: now)
        try ledger.save(b, used: 20, sample: sample(0, ["in": 100]), now: now)
        b.nodeIDs.insert("n")
        XCTAssertThrowsError(try ledger.save(b, used: nil, sample: nil, now: now))
        try ledger.save(b, used: nil, sample: sample(10, ["in": 130]), now: now.addingTimeInterval(10))
        _ = try ledger.ingest(sample(20, ["in": 140]))
        XCTAssertEqual(ledger.accounts[a.id]?.used, 40)
        XCTAssertEqual(ledger.accounts[b.id]?.used, 30)
        ledger.remove(b.id)
        XCTAssertEqual(ledger.accounts[a.id]?.used, 40)
        try ledger.validate()
    }

    func testLowerAllowanceConflictReportsSettledUsageWithoutWriting() throws {
        var plan = makePlan(cap: 100)
        var ledger = Ledger()
        try ledger.save(plan, used: 60, sample: sample(0, ["in": 100]), now: now)
        plan.quota = 80
        let latest = sample(1, ["in": 130])
        for used in [nil, Int64(70)] {
            XCTAssertThrowsError(try ledger.save(plan, used: used, sample: latest, now: latest.date)) {
                XCTAssertEqual($0 as? LedgerError, .truncation(used: 90))
            }
            XCTAssertEqual(ledger.accounts[plan.id]?.used, 60)
            XCTAssertEqual(ledger.plans.first?.quota, 100)
        }
        try ledger.save(plan, used: 70, sample: latest, now: latest.date, allowTruncation: true)
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 70)
        XCTAssertEqual(ledger.plans.first?.quota, 80)
    }

    func testQuotaEditsKeepAdvancingCappedBaseline() throws {
        var plan = makePlan(cap: 100)
        var ledger = Ledger()
        try ledger.save(plan, used: 95, sample: sample(0, ["in": 100]), now: now)
        _ = try ledger.ingest(sample(1, ["in": 120]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 100)
        plan.quota = 150
        try ledger.save(plan, used: nil, sample: sample(2, ["in": 136]), now: now.addingTimeInterval(2))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 100)
        _ = try ledger.ingest(sample(3, ["in": 139]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 103)
        for (index, quota) in [Int64(90), 150].enumerated() {
            plan.quota = quota
            let time = TimeInterval(index + 4)
            try ledger.save(plan, used: nil, sample: sample(time, ["in": 139]), now: now.addingTimeInterval(time),
                            allowTruncation: true)
            XCTAssertEqual(ledger.accounts[plan.id]?.used, 90)
        }
    }

    func testChangingQuotaRequiresSnapshotOnlyWhenCalibrated() throws {
        var plan = makePlan(cap: 80)
        var ledger = Ledger()
        try ledger.save(plan, used: nil, sample: nil, now: now)
        plan.quota = 100
        try ledger.save(plan, used: nil, sample: nil, now: now)
        try ledger.save(plan, used: 95, sample: sample(0, ["in": 70]), now: now)
        plan.quota = 150
        XCTAssertThrowsError(try ledger.save(plan, used: nil, sample: nil, now: now)) { error in
            XCTAssertEqual(error as? LedgerError, .sampleRequired)
        }
        XCTAssertEqual(ledger.plans.first?.quota, 100)
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 95)
        try ledger.save(plan, used: nil, sample: sample(1, ["in": 100]), now: now.addingTimeInterval(1))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 100)
        _ = try ledger.ingest(sample(2, ["in": 103]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 103)
    }

    func testEditingOnePlanOnlySilencesThatPlansReminders() throws {
        var rules = Reminders()
        rules.enabled = true
        rules.fast = false
        for calibrating in [true, false] {
            var ledger = Ledger()
            var a = makePlan(cap: 100)
            let b = makePlan("South", cap: 100)
            for plan in [a, b] {
                try ledger.save(plan, used: 80, sample: sample(0, ["in": 0, "south": 0]), now: now)
            }
            // Both cross the old threshold while editing A. B must notify once.
            if !calibrating { a.quota = 120 }
            let events = try ledger.save(a, used: calibrating ? 80 : nil,
                                         sample: sample(1, ["in": 10, "south": 10]),
                                         now: now.addingTimeInterval(1), reminders: rules)
            XCTAssertEqual(events, [Notice(planID: b.id, kind: .low)])
            XCTAssertEqual(ledger.accounts[b.id]?.used, 90)
            // Returning both to the safe range and crossing again must alert only A.
            try ledger.save(b, used: 80, sample: sample(2, ["in": 10, "south": 10]),
                            now: now.addingTimeInterval(2), reminders: rules)
            let next = try ledger.ingest(sample(3, ["in": 28, "south": 20]), reminders: rules)
            XCTAssertEqual(next, [Notice(planID: a.id, kind: .low)])
        }
    }

    func testOfflineAndLiveResetsAreIndependent() throws {
        let north = makePlan(day: 16)
        let south = makePlan("South")
        let pending = makePlan("Other", day: 16)
        var ledger = Ledger()
        let initial = sample(0, ["in": 100, "south": 100])
        try ledger.save(north, used: 40, sample: initial, now: now)
        try ledger.save(south, used: 50, sample: initial, now: now)
        try ledger.save(pending, used: nil, sample: nil, now: now)
        var live = ledger
        _ = try live.ingest(sample(43_200, ["in": 155, "south": 160]), boundary: now.addingTimeInterval(43_200))
        XCTAssertEqual(live.accounts[north.id]?.used, 0)
        XCTAssertEqual(live.accounts[north.id]?.calibrated, true)
        XCTAssertEqual(live.accounts[pending.id]?.calibrated, false)
        XCTAssertEqual(live.accounts[south.id]?.used, 110)
        _ = try live.ingest(sample(0, ["in": 110, "south": 110]))
        _ = try live.ingest(sample(43_205, ["in": 160, "south": 180]))
        XCTAssertEqual(live.accounts[north.id]?.used, 5)
        XCTAssertEqual(live.accounts[south.id]?.used, 130)
        _ = try ledger.ingest(sample(54_000, ["in": 200, "south": 180]))
        XCTAssertEqual(ledger.accounts[north.id]?.calibrated, false)
        XCTAssertEqual(ledger.accounts[north.id]?.uncertain, true)
        XCTAssertEqual(ledger.accounts[south.id]?.used, 130)
        _ = try ledger.ingest(sample(43_200 + 31 * 86_400, ["in": 300]), boundary: now.addingTimeInterval(43_200 + 31 * 86_400))
        XCTAssertEqual(ledger.accounts[north.id]?.calibrated, true)
        XCTAssertEqual(ledger.accounts[pending.id]?.calibrated, false)
        XCTAssertEqual(ledger.accounts[south.id]?.calibrated, false)
    }

    func testBoundaryTimerCannotMaskAnEarlierMissedReset() throws {
        let first = makePlan(day: 16)
        var second = makePlan("South", day: 16)
        second.minute = 1
        var ledger = Ledger()
        for plan in [first, second] {
            try ledger.save(plan, used: 30, sample: sample(0, [:]), now: now)
        }
        _ = try ledger.ingest(sample(43_260, [:]), boundary: now.addingTimeInterval(43_260))
        XCTAssertEqual(ledger.accounts[first.id]?.calibrated, false)
        XCTAssertEqual(ledger.accounts[first.id]?.uncertain, true)
        XCTAssertEqual(ledger.accounts[second.id]?.calibrated, true)
    }

    func testEditingResetChangesOnlyWhenCycleWouldChange() throws {
        var ledger = Ledger()
        var plan = makePlan()
        try ledger.save(plan, used: 15, sample: sample(0, [:]), now: now)
        plan.unit = .gb
        plan.name = "New label"
        try ledger.save(plan, used: nil, sample: nil, now: now)
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 15)
        plan.day = 9
        try ledger.save(plan, used: nil, sample: nil, now: now)
        XCTAssertEqual(ledger.accounts[plan.id]?.calibrated, false)
        XCTAssertEqual(ledger.accounts[plan.id]?.cycle, Cycle(plan: plan, at: now))
    }

    func testThresholdsCrossOnceAndSurviveRestart() throws {
        var rules = Reminders()
        rules.enabled = true
        var ledger = Ledger()
        let plan = makePlan(cap: 100)
        try ledger.save(plan, used: 0, sample: sample(0, ["in": 0]), now: now)
        XCTAssertEqual(try ledger.ingest(sample(1, ["in": 70]), reminders: rules).map(\.kind), [.fast])
        XCTAssertEqual(try ledger.ingest(sample(2, ["in": 90]), reminders: rules).map(\.kind), [.low])
        XCTAssertEqual(try ledger.ingest(sample(3, ["in": 100]), reminders: rules).map(\.kind), [.empty])
        var loaded = try JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(ledger))
        try loaded.save(plan, used: 0, sample: sample(4, ["in": 100]), now: now.addingTimeInterval(4))
        XCTAssertTrue(try loaded.ingest(sample(5, ["in": 200]), reminders: rules).isEmpty)
        var fresh = Ledger()
        try fresh.save(plan, used: 0, sample: sample(0, ["in": 0]), now: now)
        XCTAssertEqual(try fresh.ingest(sample(1, ["in": 120]), reminders: rules).map(\.kind), [.empty])
    }

    func testUnreliableSamplesDoNotNotify() throws {
        let plan = makePlan(cap: 100)
        var rules = Reminders()
        rules.enabled = true
        var ledger = Ledger()
        try ledger.save(plan, used: 80, sample: sample(0, ["in": 40, "out": 1]), now: now)
        XCTAssertThrowsError(try ledger.ingest(sample(1, ["in": -1]), reminders: rules))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 80)
        XCTAssertTrue(try ledger.ingest(sample(2, ["in": 2, "out": 20]), reminders: rules).isEmpty)
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 99)
        XCTAssertEqual(ledger.accounts[plan.id]?.uncertain, true)
    }

    func testExactlyTenPercentagePointsTriggersFastReminder() throws {
        let plan = makePlan(cap: 100)
        let cycle = Cycle(plan: plan, at: now)
        let finish = cycle.start.addingTimeInterval(cycle.end.timeIntervalSince(cycle.start) * 0.4)
        let delta = finish.timeIntervalSince(now)
        var ledger = Ledger()
        var rules = Reminders()
        rules.enabled = true
        try ledger.save(plan, used: 0, sample: sample(delta - 1, ["out": 0]), now: finish)
        let notices = try ledger.ingest(sample(delta, ["out": 50]), reminders: rules)
        XCTAssertEqual(notices.map(\.kind), [.fast])
    }

    func testDisappearingKeyNeverDeductsOrReplaysHistory() throws {
        let plan = makePlan()
        var ledger = Ledger()
        try ledger.save(plan, used: 300, sample: sample(0, ["in": 1, "out": 40]), now: now)
        _ = try ledger.ingest(sample(1, ["in": 2]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 301)
        _ = try ledger.ingest(sample(2, ["in": 4, "out": 640]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 303)
        _ = try ledger.ingest(sample(3, ["in": 5, "out": 641]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 305)
        XCTAssertEqual(ledger.accounts[plan.id]?.uncertain, true)
    }

    func testInvalidAndStaleEditsAreTransactional() throws {
        let plan = makePlan(day: 18)
        var ledger = Ledger()
        try ledger.save(plan, used: 300, sample: sample(0, ["in": 4]), now: now)
        for change in [0, 32] {
            var bad = plan
            bad.day = change
            XCTAssertThrowsError(try ledger.save(bad, used: nil, sample: sample(1, ["in": 11]), now: now))
        }
        XCTAssertThrowsError(try ledger.save(plan, used: 1, sample: sample(-1, ["in": 1]), now: now))
        XCTAssertThrowsError(try ledger.save(plan, used: 1, sample: sample(1, ["in": -1]), now: now))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 300)
        XCTAssertEqual(ledger.accounts[plan.id]?.sampledAt, now)
        _ = try ledger.ingest(sample(2, ["in": 6]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 302)
    }

    func testEmptySnapshotIsNotAnAbsentSnapshot() throws {
        let plan = makePlan()
        var ledger = Ledger()
        try ledger.save(plan, used: nil, sample: nil, now: now)
        XCTAssertEqual(ledger.accounts[plan.id]?.calibrated, false)
        XCTAssertThrowsError(try ledger.save(plan, used: 40, sample: nil, now: now))
        XCTAssertEqual(ledger.accounts[plan.id]?.calibrated, false)
        try ledger.save(plan, used: 40, sample: sample(0, [:]), now: now)
        XCTAssertEqual(ledger.accounts[plan.id]?.calibrated, true)
        _ = try ledger.ingest(sample(5, ["in": 1_000]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 40)
        XCTAssertEqual(ledger.accounts[plan.id]?.uncertain, true)
        _ = try ledger.ingest(sample(6, ["in": 1_001]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 41)
    }

    func testDuplicateAndLateSnapshotsDoNotUndoCalibration() throws {
        let plan = makePlan()
        var ledger = Ledger()
        try ledger.save(plan, used: 400, sample: sample(0, ["in": 1_000]), now: now)
        _ = try ledger.ingest(sample(-1, ["in": 980]))
        _ = try ledger.ingest(sample(1, ["in": 1_025]))
        _ = try ledger.ingest(sample(1, ["in": 1_025]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 425)
        XCTAssertEqual(ledger.accounts[plan.id]?.uncertain, false)
        XCTAssertThrowsError(try ledger.save(plan, used: -1, sample: sample(2, [:]), now: now))
        XCTAssertThrowsError(try ledger.save(plan, used: 1_001, sample: sample(2, [:]), now: now))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 425)
    }

    func testDirectionalDeltasAndCounterRollbackAreIndependent() throws {
        let plan = makePlan()
        var ledger = Ledger()
        try ledger.save(plan, used: 0, sample: sample(0, ["in": 100, "out": 40]), now: now)
        _ = try ledger.ingest(sample(10, ["in": 130, "out": 45]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 35)
        _ = try ledger.ingest(sample(20, ["in": 2, "out": 52]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 42)
        XCTAssertEqual(ledger.accounts[plan.id]?.uncertain, true)
        _ = try ledger.ingest(sample(30, ["in": 5, "out": 53]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 46)
        try ledger.save(plan, used: 47, sample: sample(30, ["in": 5, "out": 53]), now: now.addingTimeInterval(30))
        XCTAssertEqual(ledger.accounts[plan.id]?.uncertain, false)
    }

    func testOverflowSafeClamping() throws {
        let plan = makePlan(cap: Int64.max)
        var ledger = Ledger()
        try ledger.save(plan, used: Int64.max - 1, sample: sample(0, ["in": 0, "out": 0]), now: now)
        _ = try ledger.ingest(sample(1, ["in": Int64.max, "out": Int64.max]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, Int64.max)
    }

    func testStateRoundTripPreservesDeltasAndDeletingOnlyOneAccount() throws {
        let plan = makePlan()
        var ledger = Ledger()
        try ledger.save(plan, used: 240, sample: sample(0, ["in": 100]), now: now)
        var loaded = try JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(ledger))
        try loaded.validate()
        _ = try loaded.ingest(sample(30, ["in": 160]))
        XCTAssertEqual(loaded.accounts[plan.id]?.used, 300)
        loaded.remove(plan.id)
        XCTAssertTrue(loaded.plans.isEmpty)
        XCTAssertTrue(loaded.accounts.isEmpty)
        try loaded.validate()
        ledger.plans.append(plan)
        XCTAssertThrowsError(try ledger.validate())
    }
}

extension LedgerTests {
    func testOnlyNewZeroDirectionsAreHarmless() throws {
        for kind in ["clean", "missing", "unknown", "rollback", "nonzero", "identity"] {
            var ledger = Ledger()
            let plan = makePlan()
            try ledger.save(plan, used: 10, sample: sample(0, ["old": 12]), now: now)
            var input = sample(1, ["old": kind == "rollback" ? 0 : 13, "new": kind == "nonzero" ? 4 : 0])
            if kind == "missing" { input.counters["old"] = nil }
            if kind == "unknown" { input.unknown = 1 }
            if kind == "identity" {
                input.nodes.append(Node(id: "t", name: "North 2"))
                input.counters["old"]?.nodeID = "t"
            }
            try ledger.ingest(input)
            XCTAssertEqual(ledger.accounts[plan.id]?.uncertain, kind != "clean", kind)
            try ledger.ingest(sample(2, ["old": 14, "new": 8, "otherZero": 0]))
            XCTAssertEqual(ledger.accounts[plan.id]?.uncertain, kind != "clean", kind)
            if kind == "clean" { XCTAssertEqual(ledger.accounts[plan.id]?.used, 20) }
        }
    }

    func testLateTrafficCannotSilentlyTruncateQuota() throws {
        var ledger = Ledger()
        var plan = makePlan(cap: 100)
        try ledger.save(plan, used: 70, sample: sample(0, ["in": 0]), now: now)
        plan.quota = 71
        XCTAssertThrowsError(try ledger.save(plan, used: nil, sample: sample(1, ["in": 10]), now: now))
        XCTAssertThrowsError(try ledger.save(plan, used: 60, sample: sample(1, ["in": 10]), now: now))
        XCTAssertEqual(ledger.plans.first?.quota, 100)
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 70)
        try ledger.ingest(sample(2, ["in": 11]))
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 81)
    }
}

extension LedgerTests {
    func testCalibrationAtOtherPlansResetKeepsNewBaseline() throws {
        let a = makePlan(), b = makePlan("South", day: 16)
        var state = AppState()
        for p in [a,b] {
            try state.ledger.save(p, used: 20, sample: sample(43_195, ["in": 10, "south": 40]), now: now)
        }
        let first = sample(43_201, ["in": 14, "south": 50])
        let prior = Meter(plan: b, state: state, now: first.date)
        XCTAssertEqual(prior.reason, .missedReset)
        XCTAssertNil(prior.used)
        try state.ledger.save(a, used: 62, sample: first, now: first.date, boundary: now.addingTimeInterval(43_200))
        try state.ledger.ingest(sample(43_202, ["in": 15, "south": 51]), boundary: now.addingTimeInterval(43_200))
        XCTAssertEqual(state.ledger.accounts[a.id]?.used, 63)
        XCTAssertEqual(state.ledger.accounts[b.id]?.used, 1)
        XCTAssertNil(state.ledger.accounts[b.id]?.reason)
    }

    func testConflictIsLiveButHistoricalGapSurvivesUntilCalibration() throws {
        let a = makePlan()
        var b = makePlan("South")
        b.groupIDs.insert("mix")
        var state = AppState()
        for p in [a,b] {
            try state.ledger.save(p, used: 20, sample: sample(0, ["in": 10]), now: now)
        }
        try state.ledger.ingest(sample(1, ["in": 11]))
        XCTAssertEqual(Meter(plan: a, state: state, now: now, conflict: true).reason, .conflict)
        b.groupIDs = []
        try state.ledger.save(b, used: nil, sample: sample(2, ["in": 12]), now: now)
        XCTAssertEqual(Meter(plan: a, state: state, now: now).reason, .counterGap)
        try state.ledger.save(a, used: 30, sample: sample(3, ["in": 13]), now: now)
        XCTAssertNil(Meter(plan: a, state: state, now: now).reason)
    }

    func testVersionOneOptionsDoNotRequireWriteAccess() throws {
        let json = #"{"version":1,"ledger":{"plans":[],"accounts":[]},"options":{"style":"stacked","reminders":{"enabled":true,"low":true,"fast":true,"empty":false,"lowPercent":18,"fastPercent":15},"login":true}}"#
        let old = try JSONDecoder().decode(AppState.self, from: Data(json.utf8))
        try old.validate()
        XCTAssertEqual(old.options.style, .stacked)
        XCTAssertTrue(old.options.login)
        XCTAssertEqual(old.options.reminders.lowPercent, 18)
        XCTAssertFalse(old.options.cliWrite)
        var updated = old
        updated.options.cliWrite = true
        let reopened = try JSONDecoder().decode(AppState.self, from: JSONEncoder().encode(updated))
        XCTAssertTrue(reopened.options.cliWrite)
    }
}
