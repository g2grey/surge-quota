import Foundation
import XCTest
@testable import QuotaCore

final class FixedResetTests: XCTestCase {
    private func instant(_ value: String) throws -> Date {
        try Date(value, strategy: .iso8601)
    }

    private func plan(_ reset: FixedReset, zone: String = "UTC") -> Plan {
        var plan = Plan()
        plan.name = "Example"
        plan.quota = 1_000
        plan.prefixes = ["A"]
        plan.timeZone = zone
        plan.fixedReset = reset
        return plan
    }

    func testThirtyCalendarDaysAcrossLeapDayAndBeforeFutureAnchor() throws {
        var p = plan(FixedReset(days: 30, year: 2024, month: 3, day: 30), zone: "Asia/Shanghai")
        p.hour = 8
        p.minute = 15
        let boundary = try instant("2024-02-29T00:15:00Z")
        let before = Cycle(plan: p, at: boundary.addingTimeInterval(-0.01))
        let after = Cycle(plan: p, at: boundary)
        XCTAssertEqual(before.start, try instant("2024-01-30T00:15:00Z"))
        XCTAssertEqual(before.end, boundary)
        XCTAssertEqual(after.start, boundary)
        XCTAssertEqual(after.end, try instant("2024-03-30T00:15:00Z"))
        XCTAssertEqual(Cycle(plan: p, at: after.end).end, try instant("2024-04-29T00:15:00Z"))
        XCTAssertEqual(after.remaining(at: boundary), 1)
    }

    func testResetsUseLocalWallClockAcrossMissingAndRepeatedTimes() throws {
        var p = plan(FixedReset(days: 31, year: 2024, month: 3, day: 10), zone: "America/New_York")
        p.hour = 2
        p.minute = 30
        let spring = try instant("2024-03-10T07:00:00Z")
        XCTAssertEqual(Cycle(plan: p, at: spring.addingTimeInterval(-1)).end, spring)
        XCTAssertEqual(Cycle(plan: p, at: spring).end, try instant("2024-04-10T06:30:00Z"))
        p.fixedReset = FixedReset(days: 1, year: 2024, month: 11, day: 3)
        p.hour = 1
        let fall = Cycle(plan: p, at: try instant("2024-11-03T06:00:00Z"))
        XCTAssertEqual(fall.start, try instant("2024-11-03T05:30:00Z"))
        XCTAssertEqual(fall.end.timeIntervalSince(fall.start), 25 * 3600)
    }

    func testInvalidFixedRulesCannotBecomeMonthlyOrClearReadings() throws {
        let now = try instant("2024-02-13T12:00:00Z")
        var p = plan(FixedReset(days: 365, year: 2023, month: 3, day: 1))
        var ledger = Ledger()
        try ledger.save(p, used: 10, sample: Sample(date: now, nodes: [], counters: [:]), now: now)
        for invalid in [FixedReset(days: 0, year: 2024, month: 1, day: 1),
                        FixedReset(days: 366, year: 2024, month: 1, day: 1),
                        FixedReset(days: 1, year: 2023, month: 2, day: 29),
                        FixedReset(days: 15, year: .max, month: .max, day: .max)] {
            p.fixedReset = invalid
            XCTAssertThrowsError(try ledger.save(p, used: nil, sample: nil, now: now))
        }
        XCTAssertEqual(ledger.accounts[p.id]?.used, 10)
    }

    func testCivilIntervalsMeetAcrossSkippedMidnightAndSkippedDate() throws {
        for (zone, timestamp) in [("America/Sao_Paulo", "2018-11-04T03:00:00Z"),
                                  ("Pacific/Apia", "2011-12-30T10:00:00Z")] {
            let p = plan(FixedReset(days: 1, year: 2024, month: 1, day: 1), zone: zone)
            let boundary = try instant(timestamp)
            let before = Cycle(plan: p, at: boundary.addingTimeInterval(-1))
            let after = Cycle(plan: p, at: boundary)
            XCTAssertEqual(before.end, boundary, zone)
            XCTAssertEqual(after.start, boundary, zone)
            XCTAssertGreaterThan(after.end, boundary, zone)
            XCTAssertEqual(Cycle(plan: p, at: after.end).start, after.end, zone)
        }
    }

    func testOnTimeResetMissedCyclesAndRecalibration() throws {
        let boundary = try instant("2024-02-29T00:00:00Z")
        let p = plan(FixedReset(days: 7, year: 2024, month: 2, day: 29))
        var state = AppState()
        func sample(_ offset: TimeInterval, _ total: Int64) -> Sample {
            Sample(date: boundary.addingTimeInterval(offset), nodes: [Node(id: "n", name: "A1")],
                   counters: ["rx": Counter(nodeID: "n", total: total)])
        }
        try state.ledger.save(p, used: 50, sample: sample(-1, 0), now: boundary.addingTimeInterval(-1))
        try state.ledger.ingest(sample(1, 150), boundary: boundary)
        try state.ledger.ingest(sample(2, 152))
        XCTAssertEqual(state.ledger.accounts[p.id]?.used, 2)
        let missed = sample(15 * 86_400, 210)
        try state.ledger.ingest(missed)
        XCTAssertEqual(state.ledger.accounts[p.id]?.reason, .missedReset)
        XCTAssertNil(Meter(plan: p, state: state, now: missed.date).used)
        try state.ledger.save(p, used: 8, sample: missed, now: missed.date)
        XCTAssertEqual(Meter(plan: p, state: state, now: missed.date).used, 8)
    }

    func testMigrationProtectsEvenWhenMonthlyAndFixedBoundsCoincide() throws {
        let now = try instant("2024-01-15T12:00:00Z")
        let rule = FixedReset(days: 31, year: 2024, month: 1, day: 1)
        var p = plan(rule)
        p.fixedReset = nil
        var state = AppState()
        try state.ledger.save(p, used: 50, sample: Sample(date: now, nodes: [], counters: [:]), now: now)
        let old = try JSONEncoder().encode(state)
        state = try JSONDecoder().decode(AppState.self, from: old)
        try state.validate()
        XCTAssertEqual(state.version, 1)
        XCTAssertNil(state.ledger.plans.first?.fixedReset)
        p.fixedReset = rule
        try state.ledger.save(p, used: nil, sample: nil, now: now)
        let updated = try JSONEncoder().encode(state)
        state = try JSONDecoder().decode(AppState.self, from: updated)
        try state.validate()
        XCTAssertEqual(state.version, 2)
        XCTAssertEqual(state.ledger.accounts[p.id]?.used, 50)
        var map = try XCTUnwrap(JSONSerialization.jsonObject(with: updated) as? [String: Any])
        XCTAssertEqual(map["version"] as? Int, 2)
        map["version"] = 1
        XCTAssertThrowsError(try JSONDecoder().decode(AppState.self, from: JSONSerialization.data(withJSONObject: map)).validate())
        p.fixedReset = nil
        try state.ledger.save(p, used: nil, sample: nil, now: now)
        XCTAssertEqual(state.version, 1)
        XCTAssertEqual(state.ledger.accounts[p.id]?.used, 50)
        p.fixedReset = FixedReset(days: 30, year: 2024, month: 1, day: 1)
        try state.ledger.save(p, used: nil, sample: nil, now: now)
        XCTAssertFalse(try XCTUnwrap(state.ledger.accounts[p.id]).calibrated)
    }

    func testMixedLedgerRoundTripPreservesBaselinesAndIndependentBoundaries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixed = plan(FixedReset(days: 30, year: 2024, month: 1, day: 1))
        var monthly = Plan()
        monthly.name = "Monthly"
        monthly.timeZone = "UTC"
        monthly.prefixes = ["B"]
        monthly.quota = 1_000
        let end = try instant("2024-01-31T00:00:00Z")
        func sample(_ seconds: TimeInterval, _ total: Int64) -> Sample {
            Sample(date: end.addingTimeInterval(seconds),
                   nodes: [Node(id: "a", name: "A1"), Node(id: "b", name: "B1")],
                   counters: ["a": Counter(nodeID: "a", total: total), "b": Counter(nodeID: "b", total: total)])
        }
        do {
            let file = try StateFile(directory: root)
            var state = AppState()
            let start = sample(-10, 5)
            for plan in [fixed, monthly] {
                try state.ledger.save(plan, used: 100, sample: start, now: start.date)
            }
            try file.save(state)
        }
        var state = try StateFile.readOnly(directory: root)
        XCTAssertEqual(state.version, 2)
        XCTAssertEqual(state.ledger.plans, [fixed, monthly])
        try state.ledger.ingest(sample(-1, 7))
        XCTAssertEqual(state.ledger.accounts[fixed.id]?.used, 102)
        try state.ledger.ingest(sample(1, 8), boundary: end)
        XCTAssertEqual(state.ledger.accounts[fixed.id]?.used, 0)
        XCTAssertEqual(state.ledger.accounts[monthly.id]?.used, 103)
        XCTAssertEqual(state.ledger.accounts[monthly.id]?.lastCalibratedAt, sample(-10, 5).date)
        try state.validate()
    }
}
