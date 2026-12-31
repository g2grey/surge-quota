import AppKit
import SwiftUI
import XCTest
import QuotaCore
@testable import QuotaPreferences
@testable import SurgeQuota

@MainActor
final class InteractionTests: XCTestCase {
    func testAppearanceDefaultsAndFallbacks() async throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        var plan = Plan()
        plan.name = "Demo"
        let legacy = try encoder.encode(plan)
        XCTAssertNil(try decoder.decode(Plan.self, from: legacy).appearance)
        plan.appearance = PlanAppearance(bar: "0288AA", menuBar: "A06AFF", text: "222233", followsBar: false)
        XCTAssertEqual(try decoder.decode(Plan.self, from: encoder.encode(plan)), plan)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        object["appearance"] = ["text": "FFF", "bar": "GHIJKL", "menuBar": "01020304"]
        let reset = try decoder.decode(Plan.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(reset.appearance?.bar)
        XCTAssertNil(reset.appearance?.menuBar)
        XCTAssertNil(reset.appearance?.text)
        var state = AppState()
        plan.quota = 1_000
        plan.appearance?.text = "01234567"
        XCTAssertThrowsError(try state.ledger.save(plan, used: nil, sample: nil, now: Date()))
        var options = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(Options())) as? [String:Any])
        options.removeValue(forKey: "warningColors")
        options["checkUpdates"] = "true"
        let decoded = try decoder.decode(Options.self, from: JSONSerialization.data(withJSONObject: options))
        XCTAssertTrue(decoded.warningColors)
        XCTAssertFalse(decoded.checkUpdates)
    }

    func testPaletteIsStableAndReadable() async throws {
        for raw in ["FF0000", "000000", "FFFFFF", "F71A4B"] {
            XCTAssertEqual(Palette.hex(try XCTUnwrap(Palette.color(raw))), raw)
        }
        var p = Plan()
        p.appearance = PlanAppearance(bar: "112233", menuBar: "330099", text: "FFFFFF")
        XCTAssertEqual(Palette.text(p, dark: false), NSColor.labelColor)
        XCTAssertEqual(Palette.hex(Palette.text(p, dark: true)), "FFFFFF")
        XCTAssertEqual(Palette.hex(Palette.bar(p, menu: true, dark: false)), "112233")
        p.appearance?.followsBar = false
        XCTAssertEqual(Palette.hex(Palette.bar(p, menu: true, dark: false)), "330099")
        for menu in [true, false] {
            let normal = Palette.bar(p, menu: menu, dark: false)
            for pace in [Pace.mild, .fast] {
                XCTAssertEqual(Palette.bar(p, menu: menu, dark: false, pace: pace, warningColors: false), normal)
                XCTAssertNotEqual(Palette.bar(p, menu: menu, dark: false, pace: pace), normal)
            }
            XCTAssertNotEqual(Palette.hex(Palette.bar(p, menu: menu, dark: true)), Palette.hex(normal))
        }
    }

    func testEscapeKeepsQuickInputWhenLeavingForSettingsOrQuit() async throws {
        let app = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = Controller()
        try await owner.attach(file: StateFile(directory: directory), directory: directory)
        defer { owner.stopServices() }
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: 0, context: nil,
                                                   characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                                                   isARepeat: false, keyCode: 53))
        let plan = Plan()
        owner.beginQuick(plan)
        owner.preferences.quickDraft?.reading = "12.50"
        owner.showSettings(.provider(plan.id))
        XCTAssertNotNil(owner.pending)
        XCTAssertFalse(owner.shouldClosePanel(for: escape))
        XCTAssertNil(owner.pending)
        XCTAssertEqual(owner.preferences.quickDraft?.reading, "12.50")
        XCTAssertEqual(owner.applicationShouldTerminate(app), .terminateCancel)
        XCTAssertNotNil(owner.pending)
        XCTAssertFalse(owner.shouldClosePanel(for: escape))
        XCTAssertNil(owner.pending)
        XCTAssertEqual(owner.preferences.quickDraft?.reading, "12.50")
        XCTAssertTrue(owner.shouldClosePanel(for: nil))
    }

    func testBusyRoutesAndDirtyQuit() async {
        var access = MenuAccess()
        XCTAssertTrue(access.styleAllowed)
        XCTAssertEqual(access.quit, .ready)
        access.quickDirty = true
        access.quick = true
        XCTAssertFalse(access.styleAllowed)
        XCTAssertFalse(access.canShowMenu)
        XCTAssertEqual(access.quit, .confirm)
        access.quickSaving = true
        XCTAssertFalse(access.canNavigate)
        XCTAssertEqual(access.quit, .blocked)
        access = MenuAccess()
        access.editor = true
        access.dirty = true
        XCTAssertTrue(access.keepEditor)
        XCTAssertEqual(access.quit, .confirm)
        access.confirming = true
        XCTAssertEqual(access.quit, .blocked)
        access = MenuAccess()
        access.busy = true
        XCTAssertFalse(access.styleAllowed)
        XCTAssertTrue(access.keepEditor)
        access = MenuAccess()
        access.suspended = true
        XCTAssertFalse(access.canRefresh)
    }

    func testIssuesAreLocalAndNeverChangeCLI() async throws {
        var p = Plan()
        p.name = "Bay"; p.quota = 80 * 1_073_741_824
        let now = Date()
        var state = AppState()
        try state.ledger.save(p, used: 20 * 1_073_741_824, sample: Sample(date: now, nodes: [], counters: [:]), now: now)
        let meter = Meter(plan: p, state: state, now: now)
        XCTAssertEqual(MeterIssue(meter, missing: true), .missing)
        XCTAssertNil(MeterIssue(meter, missing: false))
        let conflict = Meter(plan: p, state: state, now: now, conflict: true)
        XCTAssertEqual(MeterIssue(conflict, missing: true), .conflict)
        let tip = MeterPresentation.hint(meter, missing: false)
        XCTAssertTrue(tip.contains("60 GiB"))
        XCTAssertTrue(tip.contains(meter.relativeReset))
        let reading = AgentResponse.status(state, now: now, tokens: [:], stale: false).plans?.first
        XCTAssertEqual(reading?.uncertain, false)
        XCTAssertNil(reading?.reason)
    }
}

extension InteractionTests {
    func testMenuReflectsOnlyCommittedChangesAndForgetsSaveError() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        let owner = Controller()
        try await owner.attach(file: file, directory: dir)
        defer { owner.stopServices() }
        let menu = owner.contextMenu()
        XCTAssertFalse(try XCTUnwrap(menu.items.first).isEnabled)
        let entries = try XCTUnwrap(menu.items[1].submenu).items
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries.map(\.state), [.on, .off, .off])
        owner.preferences.bridge.busy = true
        XCTAssertFalse(owner.contextMenu().items[1].isEnabled)
        await owner.changeStyle(.initials)
        XCTAssertEqual(owner.state.options.style, .progress)
        owner.preferences.bridge.busy = false
        await owner.changeStyle(.stacked)
        XCTAssertEqual(try file.load().options.style, .stacked)
        XCTAssertEqual(owner.contextMenu().items[1].submenu?.items.last?.state, .on)
        let state = dir.appendingPathComponent("state.json")
        try FileManager.default.moveItem(at: state, to: dir.appendingPathComponent("previous"))
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: false)
        await owner.changeStyle(.initials)
        XCTAssertEqual(owner.state.options.style, .stacked)
        owner.preparePanel()
        XCTAssertNotNil(owner.panelError)
        owner.preparePanel()
        XCTAssertNil(owner.panelError)
    }

    func testOnlySavedPermissionAllowsChecksAndPanelSnapshotsDoNotShift() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        let owner = Controller()
        var attempts = 0
        let checker = UpdateChecker(directory: dir, currentVersion: "1.2.0", fetch: {
            XCTAssertEqual(try? file.load().options.checkUpdates, true)
            attempts += 1
            return .release(UpdateVersion("1.3.0")!)
        })
        try await owner.attach(file: file, directory: dir, updates: checker)
        defer { owner.stopServices() }
        let model = owner.preferences
        let bridge = model.bridge
        owner.preparePanel()
        bridge.onCheck()
        var drift = model.options
        drift.checkUpdates = true
        try await model.onOptions(drift)
        XCTAssertFalse(try file.load().options.checkUpdates)
        XCTAssertEqual(attempts, 0)

        let state = dir.appendingPathComponent("state.json")
        let backup = dir.appendingPathComponent("backup")
        func blockWrites() throws {
            try FileManager.default.moveItem(at: state, to: backup)
            try FileManager.default.createDirectory(at: state, withIntermediateDirectories: false)
        }
        func restore() throws {
            try FileManager.default.removeItem(at: state)
            try FileManager.default.moveItem(at: backup, to: state)
        }
        try blockWrites()
        do { try await bridge.onUpdateToggle(true); XCTFail("permission wasn't saved") } catch is UserError {}
        XCTAssertFalse(checker.checking)
        XCTAssertEqual(attempts, 0)
        try restore()
        try await bridge.onUpdateToggle(true)
        try await waitForChecker(checker)
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(owner.panelVersion)
        owner.preparePanel()
        XCTAssertEqual(owner.panelVersion, "1.3.0")
        owner.ignoreUpdate("1.3.0")
        XCTAssertNil(owner.panelVersion)
        bridge.onCheck()
        try await waitForChecker(checker)
        XCTAssertEqual(bridge.manualVersion, "1.3.0")
        owner.preparePanel()
        XCTAssertNil(owner.panelVersion)
        try blockWrites()
        do { try await bridge.onUpdateToggle(false); XCTFail("disable wasn't saved") } catch is UserError {}
        XCTAssertTrue(bridge.updatePaused)
        XCTAssertNil(bridge.manualVersion)
        try restore()
        try await model.onOptions(Options())
        XCTAssertTrue(try file.load().options.checkUpdates)
        owner.preparePanel()
        bridge.onCheck()
        XCTAssertFalse(checker.checking)
        XCTAssertEqual(attempts, 2)
        try await bridge.onUpdateToggle(false)
        XCTAssertFalse(bridge.updatePaused)
        XCTAssertFalse(try file.load().options.checkUpdates)
        await checker.finishPendingChanges()
    }

    private func waitForChecker(_ checker: UpdateChecker) async throws {
        let timeout = ContinuousClock.now + .seconds(5)
        while checker.checking && ContinuousClock.now < timeout { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(checker.checking)
    }

    func testBudgetIsHiddenForMissingAndStaleSamplesAndCanBeReadInBothAppearances() async throws {
        _ = NSApplication.shared
        let now = Date()
        var p = Plan()
        p.name = "Fictional Bay — A very long plan name"
        p.timeZone = "America/Los_Angeles"
        p.day = 1
        p.quota = 80 * VolumeUnit.gib.bytes
        p.appearance = PlanAppearance(bar: "EEEEFF", menuBar: "000000", text: "FFFFFF", followsBar: false)
        var state = AppState()
        try state.ledger.save(p, used: VolumeUnit.gib.bytes, sample: Sample(date: now, nodes: [], counters: [:]), now: now)
        let meter = Meter(plan: p, state: state, now: now)
        let budget = try XCTUnwrap(meter.budget)
        XCTAssertTrue(MeterPresentation.hint(meter, missing: false, budget: true).contains(budget))
        XCTAssertFalse(MeterPresentation.hint(meter, missing: true, budget: true).contains(budget))
        XCTAssertFalse(MeterPresentation.hint(meter, missing: false, budget: false).contains(budget))
        XCTAssertTrue(MeterPresentation.resetDate(meter).contains(p.timeZone))
        for theme in [ColorScheme.light, .dark] {
            let row = MeterRow(meter: meter, missing: true, expanded: true, calibrate: {})
                .frame(width: 370).environment(\.colorScheme, theme)
            let image = try XCTUnwrap(ImageRenderer(content: row).nsImage)
            XCTAssertEqual(image.size.width, 370)
            XCTAssertLessThan(image.size.height, 265)
        }
    }
}
