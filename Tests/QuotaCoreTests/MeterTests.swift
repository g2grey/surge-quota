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

extension MeterTests {
    func testPanelAndCalibrationUseTheSamePrecisionAndUnit() {
        for unit in [VolumeUnit.gb, .gib] {
            for bytes in [0, 1, unit.bytes * 6 / 1000, unit.bytes / 4, 1000 * unit.bytes, Int64.max] {
                let number = QuotaText.volume(bytes, unit: unit)
                XCTAssertEqual(Amount.display(bytes, in: unit), number + " " + unit.rawValue)
                if bytes > 0 && bytes < unit.bytes / 100 { XCTAssertEqual(number, "<0.01") }
            }
        }
    }
}

extension MeterTests {
    private var pool: Plan {
        var p = Plan()
        p.name = "Pool"
        p.timeZone = "UTC"
        p.quota = 100 * p.unit.bytes
        return p
    }

    func testRelativeResetAndReferenceBudgetUseElapsedSeconds() throws {
        let plan = pool
        let start = Date(timeIntervalSince1970: 1_704_067_200) // 2024-01-01 00:00 UTC
        var state = AppState()
        try state.ledger.save(plan, used: 40 * plan.unit.bytes,
                              sample: Sample(date: start, nodes: [], counters: [:]), now: start)
        let end = Cycle(plan: plan, at: start).end
        func meter(_ seconds: Double) -> Meter {
            Meter(plan: plan, state: state, now: end.addingTimeInterval(-seconds))
        }
        XCTAssertEqual(meter(864_000).budget, tr("日均可用 6 GiB", "6 GiB per day"))
        XCTAssertEqual(meter(129_600).budget, tr("日均可用 40 GiB", "40 GiB per day"))
        XCTAssertEqual(meter(86_400).budget, tr("日均可用 60 GiB", "60 GiB per day"))
        XCTAssertEqual(meter(86_399).budget, tr("重置前可用 60 GiB", "60 GiB until reset"))
        XCTAssertEqual(meter(86_400).relativeReset, tr("1 天后重置", "Resets in 1 day"))
        XCTAssertEqual(meter(86_399).relativeReset, tr("23 小时后重置", "Resets in 23 hours"))
        XCTAssertEqual(meter(3_600).relativeReset, tr("1 小时后重置", "Resets in 1 hour"))
        XCTAssertEqual(meter(3_599).relativeReset, tr("59 分钟后重置", "Resets in 59 minutes"))
        XCTAssertEqual(meter(60).relativeReset, tr("1 分钟后重置", "Resets in 1 minute"))
        XCTAssertEqual(meter(59.9).relativeReset, tr("不足 1 分钟后重置", "Resets in under 1 minute"))
        XCTAssertNil(meter(0).budget)
        XCTAssertNil(meter(0).lastCalibratedAt)
        XCTAssertEqual(meter(0).relativeReset, tr("29 天后重置", "Resets in 29 days"))
    }

    func testBudgetHandlesDSTTinyAndLargeBalancesAndUnreliableStates() throws {
        var plan = pool
        plan.timeZone = "America/New_York"
        plan.day = 11
        plan.unit = .gb
        plan.quota = Int64.max
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2024-03-10T05:00:00Z"))
        let sample = Sample(date: now, nodes: [], counters: [:])
        var state = AppState()
        func meter(_ at: Date = now, conflict: Bool = false) -> Meter {
            Meter(plan: plan, state: state, now: at, conflict: conflict)
        }
        XCTAssertNil(meter().budget)
        try state.ledger.save(plan, used: nil, sample: sample, now: now)
        XCTAssertNil(meter().budget)
        try state.ledger.save(plan, used: 0, sample: sample, now: now)
        XCTAssertEqual(meter().relativeReset, tr("23 小时后重置", "Resets in 23 hours"))
        XCTAssertNil(meter(conflict: true).budget)
        let end = Cycle(plan: plan, at: now).end
        let next = Sample(date: end, nodes: [], counters: [:])
        try state.ledger.ingest(next, boundary: end)
        let half = end.addingTimeInterval(29 * 86_400)
        XCTAssertEqual(meter(half).budget, tr("日均可用 4611686018.43 GB", "4611686018.43 GB per day"))
        try state.ledger.save(plan, used: plan.quota - 1, sample: next, now: end)
        XCTAssertEqual(meter(half).budget, tr("日均可用 <0.01 GB", "<0.01 GB per day"))
        try state.ledger.save(plan, used: plan.quota, sample: next, now: end)
        XCTAssertNil(meter(half).budget)
        XCTAssertEqual(meter(half).pace, .normal)
    }

    func testPaceUsesExactThresholdsEvenWithoutNotifications() throws {
        var p = pool
        p.quota = 10_000
        let start = Date(timeIntervalSince1970: 1_704_067_200)
        func pace(_ timeLeft: Int, _ balance: Int64, threshold: Int = 10) throws -> Pace {
            var state = AppState()
            state.options.reminders.fastPercent = threshold
            state.options.reminders.enabled = false
            state.options.reminders.fast = false
            try state.ledger.save(p, used: p.quota - balance,
                                  sample: Sample(date: start, nodes: [], counters: [:]), now: start)
            let now = start.addingTimeInterval(31 * 86_400 * Double(10_000 - timeLeft) / 10_000)
            return Meter(plan: p, state: state, now: now).pace
        }
        for (left, expected) in [(5_990, Pace.normal), (5_501, .normal), (5_500, .mild),
                                 (5_001, .mild), (5_000, .fast)] {
            XCTAssertEqual(try pace(6_000, Int64(left)), expected)
        }
        XCTAssertEqual(try pace(5_040, 4_980, threshold: 1), .normal)
        XCTAssertEqual(try pace(99, 1, threshold: 1), .normal)
        XCTAssertEqual(try pace(9_999, 9_901, threshold: 1), .normal)
        XCTAssertEqual(try pace(5_000, 4_951, threshold: 1), .normal)
        XCTAssertEqual(try pace(6_000, 5_850, threshold: 3), .mild)
        XCTAssertEqual(try pace(10_000, 5_000, threshold: 100), .mild)
        XCTAssertEqual(try pace(10_000, 0, threshold: 100), .normal)
    }

    func testSignedDifferenceUsesThePlanUnitFamily() {
        XCTAssertEqual(Amount.difference(0, in: .gb), tr("无差额", "No difference"))
        XCTAssertEqual(Amount.difference(1, in: .gib), tr("+不足 0.01 MiB", "+<0.01 MiB"))
        XCTAssertEqual(Amount.difference(-9_999, in: .gb), tr("−不足 0.01 MB", "−<0.01 MB"))
        XCTAssertEqual(Amount.difference(10_000, in: .gb), "+0.01 MB")
        XCTAssertEqual(Amount.difference(13_107_200, in: .gib), "+12.5 MiB")
        XCTAssertEqual(Amount.difference(-13_107_200, in: .gb), "−13.11 MB")
        XCTAssertEqual(Amount.difference(VolumeUnit.gb.bytes, in: .gb), "+1 GB")
        XCTAssertEqual(Amount.difference(-VolumeUnit.gib.bytes, in: .gib), "−1 GiB")
        XCTAssertEqual(Amount.difference(.min, in: .gib), "−8589934592 GiB")
    }
}
