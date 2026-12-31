import Foundation
import QuotaCore
@testable import QuotaPreferences
import XCTest

final class AutomaticPresentationTests: XCTestCase {
    func testChecksOnlyWhenOnePercentDoesNotExceedTheIgnoreLimit() {
        var plan = Plan()
        plan.quota = 1_000_000_099 // Rounded down to the last byte, 1% is still exactly 10 MB.
        let small = AutomaticRequirements(plan: plan)
        XCTAssertTrue(small.increase.contains(tr("只自动核对", "require confirmation")))
        XCTAssertFalse(small.increase.contains("1%"))

        plan.quota = 1_000_000_100
        let regular = AutomaticRequirements(plan: plan)
        XCTAssertTrue(regular.increase.contains("1%"))
        XCTAssertTrue(regular.increase.contains("10 MB"))
        XCTAssertTrue(regular.increase.contains("9.54 MiB"))
        XCTAssertNotEqual(small.review, regular.review)
    }

    func testIncreaseUsesPlanUnitAndThresholdStaysDecimal() {
        for unit in VolumeUnit.allCases {
            var plan = Plan()
            plan.unit = unit
            plan.quota = 100 * unit.bytes
            let text = AutomaticRequirements(plan: plan).increase
            XCTAssertTrue(text.contains("10 MB"))
            XCTAssertTrue(text.contains("1 " + unit.rawValue))
            XCTAssertFalse(text.contains(tr("约", "about")))
        }
    }

    func testOnlyRoundedLimitsAreMarkedApproximate() {
        var plan = Plan()
        for (unit, limit, displayed, rounded) in [
            (VolumeUnit.gb, Int64(5_000_000_000), "5 GB", false),
            (.gb, 1_230_000_000, "1.23 GB", false),
            (.gb, 1_230_000_001, "1.23 GB", true),
            (.gb, 25_500_000, "25.5 MB", false),
            (.gib, 1_342_177_280, "1.25 GiB", false),
            (.gib, 1_342_177_279, "1.25 GiB", true),
            (.gib, 13_107_200, "12.5 MiB", false),
            (.gib, 10_000_001, "9.54 MiB", true)
        ] {
            plan.unit = unit
            plan.quota = limit * 100
            let text = AutomaticRequirements(plan: plan).increase
            XCTAssertTrue(text.contains(displayed), text)
            XCTAssertEqual(text.contains(tr("约", "about")), rounded, text)
        }
    }

    func testShortRangeUsesPlanTimeZoneAtNewYear() throws {
        var plan = Plan()
        plan.timeZone = "Asia/Shanghai"
        let date = try Date("2027-01-15T00:00:00Z", strategy: .iso8601)
        let cycle = Cycle(plan: plan, at: date)
        let zone = try XCTUnwrap(TimeZone(identifier: plan.timeZone))
        // January 1 to February 1 in Shanghai, but December 31 to January 31 in UTC.
        let local = cycle.shortRange(in: zone)
        XCTAssertFalse(local.contains("2026"))
        XCTAssertFalse(local.contains("2027"))
        let utc = cycle.shortRange(in: .gmt)
        XCTAssertTrue(utc.contains("2026"))
        XCTAssertTrue(utc.contains("2027"))
    }
}
