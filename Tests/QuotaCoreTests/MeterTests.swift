import Foundation
import XCTest
@testable import QuotaCore

final class MeterTests: XCTestCase {
    func testNeverShowPriorCycleBalanceAfterSleep() throws {
        var plan = Plan()
        plan.name = "Pool"
        plan.quota = 400
        plan.prefixes = ["North"]
        plan.timeZone = "UTC"
        let now = Date(timeIntervalSince1970: 1_705_320_000)
        var state = AppState()
        let sample = Sample(date: now, nodes: [], counters: [:])
        try state.ledger.save(plan, used: 100, sample: sample, now: now)
        XCTAssertEqual(Meter(plan: plan, state: state, now: now).ratio, 0.75)
        let boundary = Cycle(plan: plan, at: now).end
        XCTAssertNil(Meter(plan: plan, state: state, now: boundary).ratio)
        XCTAssertNil(Meter(plan: Plan(), state: state, now: now).ratio)
    }
}
