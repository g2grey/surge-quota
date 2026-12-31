import AppKit
import SwiftUI
import XCTest
import QuotaCore
@testable import QuotaPreferences

@MainActor
final class SettingsLayoutTests: XCTestCase {
    func testSyntheticSettingsAtMinimumWidth() async throws {
        _ = NSApplication.shared
        let model = PreferencesModel()
        var plan = Plan()
        plan.name = "North · Example plan with a long display name"
        plan.quota = 100 * plan.unit.bytes
        plan.groupIDs = ["example"]
        var lake = Plan()
        lake.name = "Lake"
        lake.quota = 80 * lake.unit.bytes
        model.plans = [plan, lake]
        model.usage[plan.id] = 36 * plan.unit.bytes
        model.bridge.automatic = [plan.id]
        model.bridge.paused = [plan.id]
        model.bridge.sampleStatus = .current
        model.connection = "Example"
        var requests = 0
        model.onProviderHost = { _, _ in requests += 1; return "example.test" }
        model.onProviderRead = { _ in XCTFail("Unexpected subscription read"); throw CancellationError() }
        try await layout(PreferencesView(model: model), "plans")
        try await layout(PlanDetail(model: model, bridge: model.bridge, plan: plan,
                                    back: {}, edit: { _ in }, automatic: {}), "detail")
        try await layout(AutomaticSection(model: model, bridge: model.bridge, plan: plan, back: {}), "automatic")
        model.bridge.paused = []
        model.bridge.checkedAt[plan.id] = Date()
        model.bridge.adjustedAt[plan.id] = Date()
        model.bridge.adjustment[plan.id] = 320 << 20
        try await layout(AutomaticSection(model: model, bridge: model.bridge, plan: plan, back: {}), "automatic-history")
        model.bridge.autoMessage[plan.id] = "Waiting for a successful subscription update more than one hour after reset."
        try await layout(PlanDetail(model: model, bridge: model.bridge, plan: plan,
                                    back: {}, edit: { _ in }, automatic: {}), "detail-note")
        model.bridge.paused = [plan.id]
        XCTAssertFalse(model.isEditing)
        XCTAssertEqual(requests, 0)
        let session = try XCTUnwrap(model.openEditor())
        defer { model.closeEditor(session) }
        try await layout(PlanEditor(model: model, session: session, plan: plan, stamp: model.stamp(plan),
                                    page: .usage, target: .manual(plan.id)) {}, "adjust", width: 560, height: 450)
        XCTAssertEqual(requests, 0)
        try await layout(PlanEditor(model: model, session: session, plan: lake, stamp: model.stamp(lake),
                                    page: .usage, target: .more(lake.id)) {}, "manual-only", width: 560, height: 450)
        XCTAssertEqual(requests, 0)
        try await layout(PlanEditor(model: model, session: session, plan: plan, stamp: model.stamp(plan),
                                    page: .usage, target: .more(plan.id)) {}, "provider", width: 560, height: 450)
        XCTAssertEqual(requests, 1)
        try await layout(PlanEditor(model: model, session: session, plan: plan, stamp: model.stamp(plan),
                                    page: .details, backTitle: "Back to Details") {}, "edit")
        model.nodes = [Node(id: "one", name: "A", groups: ["example": "North"])]
        try await layout(PlanEditor(model: model, session: session, plan: plan, stamp: model.stamp(plan),
                                    page: .matching, backTitle: "Back to Details") {}, "matching")
        XCTAssertFalse(model.bridge.dirty)
    }

    func testAppearanceAndGeneralAtMinimumSize() async throws {
        _ = NSApplication.shared
        let model = PreferencesModel()
        model.plans = ["North", "Lake", "Pine"].map { name in
            var plan = Plan()
            plan.name = name
            plan.quota = 100 * plan.unit.bytes
            return plan
        }
        model.options.theme = .custom
        model.options.customColors = PlanAppearance(bar: "FFFFFF", text: "F2F2F2")
        model.options.reminders.fastPercent = 100
        model.notificationStatus = "Permission hasn’t been granted. Turn notifications off and back on to request it."
        model.options.reminders.enabled = true
        try await layout(PreferencesView(model: model), "appearance", tab: 1)
        try await layout(PreferencesView(model: model), "general", tab: 2)
        try await layout(CustomThemeEditor(options: model.options) { _ in }, "custom", width: 550, height: 370)
        XCTAssertFalse(model.isEditing)
        XCTAssertFalse(model.bridge.dirty)
    }

    func testSyntheticExamples() async throws {
        _ = NSApplication.shared
        let model = PreferencesModel()
        let examples = ["North", "Lake", "Pine"].enumerated().map { index, name in
            var plan = Plan()
            plan.name = name
            plan.timeZone = "UTC"
            plan.day = index == 0 ? 1 : 15
            if index == 1 { plan.fixedReset = FixedReset(days: 30, year: 2026, month: 12, day: 3) }
            plan.quota = 100 * plan.unit.bytes
            plan.groupIDs = [name]
            return ImportCandidate(id: name, plan: plan, matched: 12, canFetch: true,
                                   used: [20, 72, 40][index] * plan.unit.bytes)
        }
        model.plans = examples.map(\.plan)
        for row in examples { model.usage[row.plan.id] = row.used }
        model.bridge.sampleStatus = .current
        model.connection = "Example"
        try await layout(PreferencesView(model: model), "list", width: 720, height: 600)
        let plan = model.plans[0]
        let session = try XCTUnwrap(model.openEditor())
        try await layout(PlanEditor(model: model, session: session, plan: plan, stamp: model.stamp(plan),
                                    page: .usage, target: .manual(plan.id)) {}, "manual", width: 560, height: 450)
        model.closeEditor(session)
        let importing = try XCTUnwrap(model.openEditor())
        defer { model.closeEditor(importing) }
        model.plans = []
        model.onDiscover = { examples }
        try await layout(ImportView(model: model, session: importing, method: .local, manual: {},
                                    imported: { _, _ in }, finish: {}), "import")
    }

    private func layout<V: View>(_ view: V, _ name: String, width: CGFloat = 640,
                                 height: CGFloat = 540, tab: Int? = nil) async throws {
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: name == "manual" || name == "list" ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.close() }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(frame.size)
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(110))
        if let tab {
            func tabs(in view: NSView) -> NSSegmentedControl? {
                if let control = view as? NSSegmentedControl, control.segmentCount == 3 { return control }
                for child in view.subviews {
                    if let control = tabs(in: child) { return control }
                }
                return nil
            }
            let control = try XCTUnwrap(tabs(in: host))
            control.selectedSegment = tab
            XCTAssertTrue(control.sendAction(control.action, to: control.target))
            try await Task.sleep(for: .milliseconds(110))
            XCTAssertEqual(control.selectedSegment, tab)
        }
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.size, frame.size, name)
        XCTAssertLessThanOrEqual(host.fittingSize.width, width, name)
        XCTAssertLessThanOrEqual(host.fittingSize.height, height, name)
    }
}
