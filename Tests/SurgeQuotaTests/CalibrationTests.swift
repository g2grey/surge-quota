import XCTest
import QuotaCore
@testable import SurgeQuota

final class CalibrationTests: XCTestCase {
    private let time = Date(timeIntervalSince1970: 1_705_320_000)
    private var plan: Plan {
        var p = Plan()
        p.name = "Plan"
        p.quota = 1000
        p.groupIDs = ["g"]
        p.timeZone = "UTC"
        return p
    }
    private func sample(_ t: Double, _ total: Int64) -> Sample {
        Sample(date: time.addingTimeInterval(t), nodes: [Node(id: "n", name: "One", groups: ["g": "Group"])],
               counters: ["key": Counter(nodeID: "n", total: total)])
    }

    func testPreviewAccountsOnlyForContinuousPostResponseTraffic() throws {
        let p = plan
        var preview = try UsageProgress(plan: p, plans: [p], used: 400, anchor: sample(0, 1000))
        try preview.observe(sample(1, 1015), plans: [p])
        try preview.observe(sample(2, 1050), plans: [p])
        XCTAssertEqual(preview.used, 450)
        try preview.observe(sample(3, .max), plans: [p])
        XCTAssertEqual(preview.used, p.quota)
    }

    func testIntermediateResetOrLostOwnershipInvalidatesPreview() throws {
        let p = plan
        var other = Plan()
        other.nodeIDs = ["n"]
        var rollback = sample(1, 10)
        var missing = sample(1, 1060)
        missing.counters = [:]
        var replacement = sample(1, 1060)
        replacement.counters["other"] = replacement.counters.removeValue(forKey: "key")
        var changed = sample(1, 1060)
        changed.nodes[0].groups = [:]
        for input in [rollback, missing, replacement, changed, sample(40 * 86400, 1060)] {
            var preview = try UsageProgress(plan: p, plans: [p], used: 400, anchor: sample(0, 1050))
            XCTAssertThrowsError(try preview.observe(input, plans: [p]))
        }
        rollback = sample(1, 1070)
        var preview = try UsageProgress(plan: p, plans: [p], used: 400, anchor: sample(0, 1050))
        XCTAssertThrowsError(try preview.observe(rollback, plans: [p, other]))
    }

    func testTicketsRejectWrongPlanExpiryEditsAndRevocation() throws {
        var state = AppState()
        let p = plan
        try state.ledger.save(p, used: 10, sample: sample(0, 1), now: time)
        var tickets = CalibrationTickets()
        XCTAssertTrue(tickets.issue(state, versions: [:], now: time).isEmpty)
        state.options.cliWrite = true
        let key = try XCTUnwrap(tickets.issue(state, versions: [:], now: time)[p.id])
        XCTAssertNotNil(tickets.lookup(key, plan: p, version: 0, now: time))
        XCTAssertNil(tickets.lookup(key, plan: plan, version: 0, now: time))
        XCTAssertNil(tickets.lookup(key, plan: p, version: 1, now: time))
        XCTAssertNil(tickets.lookup(key, plan: p, version: 0, now: time.addingTimeInterval(121)))
        tickets = CalibrationTickets()
        XCTAssertNil(tickets.lookup(key, plan: p, version: 0, now: time))
    }
}
