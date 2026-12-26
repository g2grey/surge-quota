import AppKit
import XCTest
import QuotaCore
import SwiftUI
@testable import SurgeQuota

@MainActor
final class MenuTests: XCTestCase {
    func testStatusNeverMovesAsUsageCrossesPercentageWidths() async throws {
        _ = NSApplication.shared
        let strip = StatusStrip()
        let now = Date(timeIntervalSince1970: 1_705_320_000)
        var state = AppState()
        for name in ["Bay", "North", "Gold"] {
            var plan = Plan()
            plan.name = name
            plan.quota = 100
            try state.ledger.save(plan, used: 0, sample: Sample(date: now, nodes: [], counters: [:]), now: now)
        }
        let full = state.ledger.plans.map { Meter(plan: $0, state: state, now: now) }
        for (i, plan) in state.ledger.plans.enumerated() {
            try state.ledger.save(plan, used: Int64(92+i*4), sample: Sample(date: now, nodes: [], counters: [:]), now: now)
        }
        let low = state.ledger.plans.map { Meter(plan: $0, state: state, now: now) }
        for style in QuotaCore.MenuStyle.allCases {
            let width = strip.update(full, style: style, paused: false, warning: false)
            XCTAssertEqual(strip.update(low, style: style, paused: false, warning: false), width)
            XCTAssertGreaterThan(strip.update(low, style: style, paused: true, warning: false), width)
            XCTAssertLessThan(width, 260)
            XCTAssertNil(strip.hitTest(.zero))
        }
    }

    func testPanelRowRendersForInitialEmptyAndExhaustedStates() async throws {
        _ = NSApplication.shared
        let now = Date(timeIntervalSince1970: 1_705_320_000)
        var state = AppState()
        var plan = Plan()
        plan.name = "Coast"
        plan.quota = 100
        for used in [nil, 0, 100] as [Int64?] {
            try state.ledger.save(plan, used: used, sample: Sample(date: now, nodes: [], counters: [:]), now: now)
            let meter = Meter(plan: plan, state: state, now: now)
            for theme in [ColorScheme.light, .dark] {
                let row = MeterRow(meter: meter, calibrate: {}).frame(width: 370).environment(\.colorScheme, theme)
                let renderer = ImageRenderer(content: row)
                let image = try XCTUnwrap(renderer.nsImage)
                XCTAssertEqual(image.size.width, 370)
                XCTAssertGreaterThan(image.size.height, 75)
                XCTAssertLessThan(image.size.height, 155)
            }
        }
    }
}
