import Foundation
import XCTest
@testable import QuotaCore

final class CycleTests: XCTestCase {
    private func reset(day: Int, hour: Int = 0, minute: Int = 0, zone: String = "UTC") -> Plan {
        var plan = Plan()
        plan.day = day
        plan.hour = hour
        plan.minute = minute
        plan.timeZone = zone
        return plan
    }

    private func instant(_ value: String) throws -> Date {
        try Date(value, strategy: .iso8601)
    }

    func testMidnightBoundaryUsesConfiguredZoneAndIsHalfOpen() throws {
        let plan = reset(day: 1, zone: "Asia/Shanghai")
        let boundary = try instant("2027-12-31T16:00:00Z")
        let before = Cycle(plan: plan, at: boundary.addingTimeInterval(-1))
        let after = Cycle(plan: plan, at: boundary)
        XCTAssertEqual(before.start, try instant("2027-11-30T16:00:00Z"))
        XCTAssertEqual(before.end, boundary)
        XCTAssertEqual(after.start, boundary)
        XCTAssertEqual(after.end, try instant("2028-01-31T16:00:00Z"))
        XCTAssertEqual(before.remaining(at: boundary), 0)
        XCTAssertEqual(after.remaining(at: boundary), 1)
        XCTAssertEqual(before.remaining(at: after.end), 0)
        XCTAssertEqual(after.remaining(at: before.start), 1)
    }

    func testClampsToLastDayWithoutLosingPreferredDay() throws {
        let plan = reset(day: 31, hour: 9, minute: 25)
        for (year, day) in [(2027, 28), (2028, 29)] {
            let edge = try instant("\(year)-02-\(day)T09:25:00Z")
            let before = Cycle(plan: plan, at: edge.addingTimeInterval(-0.01))
            XCTAssertEqual(before.start, try instant("\(year)-01-31T09:25:00Z"))
            XCTAssertEqual(before.end, edge)
            let after = Cycle(plan: plan, at: edge)
            XCTAssertEqual(after.start, edge)
            XCTAssertEqual(after.end, try instant("\(year)-03-31T09:25:00Z"))
        }
    }

    func testMissingSpringHourResetsAtFirstValidTime() throws {
        let plan = reset(day: 10, hour: 2, minute: 30, zone: "America/New_York")
        let edge = try instant("2024-03-10T07:00:00Z")
        XCTAssertEqual(Cycle(plan: plan, at: edge.addingTimeInterval(-1)).end, edge)
        let cycle = Cycle(plan: plan, at: edge)
        XCTAssertEqual(cycle.start, edge)
        XCTAssertEqual(cycle.end, try instant("2024-04-10T06:30:00Z"))
        let halfway = edge.addingTimeInterval(cycle.end.timeIntervalSince(edge) * 0.5)
        XCTAssertEqual(cycle.remaining(at: halfway), 0.5, accuracy: 1e-12)
    }

    func testRepeatedFallHourUsesFirstOccurrence() throws {
        let plan = reset(day: 3, hour: 1, minute: 30, zone: "America/New_York")
        let first = try instant("2024-11-03T05:30:00Z")
        let second = try instant("2024-11-03T06:30:00Z")
        let cycle = Cycle(plan: plan, at: second)
        XCTAssertEqual(cycle.start, first)
        XCTAssertEqual(cycle, Cycle(plan: plan, at: first))
        XCTAssertEqual(cycle.end, try instant("2024-12-03T06:30:00Z"))
    }
}
