import AppKit
import QuotaCore
import SwiftUI
import XCTest
@testable import QuotaPreferences

@MainActor
final class InteractionTests: XCTestCase {
    func testDraftProtectionIsScopedToTheCurrentSession() async throws {
        let model = PreferencesModel()
        let first = try XCTUnwrap(model.openEditor())
        model.report(first, dirty: true, busy: true, confirming: true)
        XCTAssertTrue(model.bridge.dirty && model.bridge.busy && model.bridge.confirming)
        model.closeEditor(first)
        XCTAssertFalse(model.bridge.dirty || model.bridge.busy || model.bridge.confirming)
        let next = try XCTUnwrap(model.openEditor())
        model.report(next, dirty: true)
        model.report(first, dirty: false, busy: true, confirming: true)
        XCTAssertTrue(model.bridge.dirty)
        XCTAssertFalse(model.bridge.busy || model.bridge.confirming)
        model.report(next, dirty: false)
        XCTAssertFalse(model.bridge.dirty)
    }

    func testQuickDirtyIncludesInvalidOrZeroInputAndClearsOnlyAfterSuccess() async {
        let model = PreferencesModel()
        var plan = Plan()
        plan.quota = plan.unit.bytes
        model.beginQuick(plan)
        model.quickDraft?.remaining = true
        XCTAssertFalse(model.quickDirty)
        model.quickDraft?.reading = "-"
        XCTAssertTrue(model.quickDirty)
        model.quickDraft?.reading = "0"
        XCTAssertTrue(model.quickDirty)
        await model.submitQuick()?.value
        XCTAssertTrue(model.quickDirty)
        model.onSave = { _, _, _, _ in }
        let task = model.submitQuick()
        XCTAssertTrue(model.quickSaving)
        await task?.value
        XCTAssertFalse(model.quickDirty)
    }

    func testReadOnlyBrowsingAndRevertedChangesDoNotPrompt() async {
        var plan = Plan()
        plan.groupIDs = ["lake"]
        plan.quota = plan.unit.bytes
        var draft = PlanDraft(plan)
        draft.setRemaining(true)
        XCTAssertFalse(draft.hasChanges(from: plan))
        XCTAssertTrue(draft.canCheckProvider(plan))
        draft.reading = "0"
        XCTAssertTrue(draft.hasChanges(from: plan))
        draft.reading = ""
        XCTAssertFalse(draft.hasChanges(from: plan))
        draft.plan.shortName = "L"
        XCTAssertTrue(draft.hasChanges(from: plan))
        draft.plan.shortName = ""
        XCTAssertFalse(draft.hasChanges(from: plan))
    }

    func testImportChangesTrackEditableFieldsNotTransientErrors() async {
        var row = ImportDraft(ImportCandidate(id: "one", plan: Plan(), matched: 1))
        let original = row.fields
        row.failed = true
        XCTAssertEqual(row.fields, original)
        row.selected.toggle()
        XCTAssertNotEqual(row.fields, original)
        row.selected.toggle()
        row.day = 5
        XCTAssertNotEqual(row.fields, original)
        row.day = 0
        row.draft.reading = "0"
        XCTAssertNotEqual(row.fields, original)
        row.draft.reading = ""
        XCTAssertEqual(row.fields, original)
    }

    func testReorderWorksByStableIDAndRejectsChangedListOrInvalidOffsets() async {
        let ids = (0..<4).map { _ in UUID() }
        let drag = PlanOrder(ids: ids)
        XCTAssertEqual(drag.moving(IndexSet(integer: 3), to: 0, current: ids), [ids[3], ids[0], ids[1], ids[2]])
        XCTAssertEqual(drag.moving(IndexSet(integer: 0), to: 4, current: ids), [ids[1], ids[2], ids[3], ids[0]])
        XCTAssertNil(drag.moving(IndexSet(integer: 0), to: 3, current: ids.reversed()))
        XCTAssertNil(drag.moving(IndexSet(integer: 1), to: 3, current: Array(ids.dropLast())))
        XCTAssertNil(drag.moving(IndexSet(integer: 1), to: 3, current: ids + [UUID()]))
        XCTAssertNil(drag.moving(IndexSet(integer: 4), to: 3, current: ids))
        XCTAssertNil(drag.moving(IndexSet(integer: 0), to: -1, current: ids))
        XCTAssertNil(drag.moving(IndexSet(integer: 0), to: 1, current: ids))
    }

    func testPinsDistinguishOverflowAndAutomaticVisibility() async {
        var plans = (0..<4).map { _ in Plan() }
        XCTAssertEqual(PinState(plans[0], in: plans), .shown)
        XCTAssertEqual(PinState(plans[3], in: plans), .overflow)
        plans[0].pinned = false
        XCTAssertEqual(PinState(plans[0], in: plans), .hidden)
        XCTAssertEqual(PinState(plans[3], in: plans), .shown)
        for i in plans.indices { plans[i].pinned = false }
        XCTAssertEqual(PinState(plans[0], in: plans), .automatic)
        XCTAssertEqual(PinState(plans[3], in: plans), .hidden)
    }

    func testAppearanceIsOnlyMaterializedWhenAColorIsChosen() async {
        var plan = Plan()
        plan.quota = plan.unit.bytes
        plan.groupIDs = ["lake"]
        var draft = PlanDraft(plan)
        let picked = NSColor(srgbRed: 1, green: 0.25, blue: 0.5, alpha: 0.2)
        let choice = Palette.hex(picked)
        XCTAssertEqual(choice, "FF4080")
        XCTAssertNil(draft.plan.appearance)
        for slot in ColorSlot.allCases {
            _ = slot.displayColor(for: draft.plan, dark: false)
            _ = slot.displayColor(for: draft.plan, dark: true)
            XCTAssertTrue(draft.canCheckProvider(plan))
        }
        let options = Options()
        ColorSlot.bar.set(choice, on: &draft.plan, options: options)
        XCTAssertTrue(draft.hasChanges(from: plan))
        XCTAssertFalse(draft.canCheckProvider(plan))
        XCTAssertEqual(draft.plan.appearance?.bar, choice)
        XCTAssertEqual(draft.plan.appearance?.followsBar, true)
        ColorSlot.menuBar.set("2563EB", on: &draft.plan, options: options)
        XCTAssertEqual(draft.plan.appearance?.followsBar, false)
        ColorSlot.menuBar.set(nil, on: &draft.plan, options: options)
        XCTAssertEqual(draft.plan.appearance?.followsBar, false)
        ColorSlot.menuBar.set(nil, on: &draft.plan, options: options, follow: true)
        XCTAssertEqual(draft.plan.appearance?.followsBar, true)
        ColorSlot.bar.set(nil, on: &draft.plan, options: options)
        XCTAssertEqual(draft.plan.appearance, PlanAppearance())
        XCTAssertTrue(draft.hasChanges(from: plan))
        draft.plan.appearance = nil
        XCTAssertNil(draft.plan.appearance)
        XCTAssertTrue(draft.canCheckProvider(plan))
    }

    func testActiveColorWellPreservesUnroundedSelectionUntilExternalChange() async throws {
        let black = try XCTUnwrap(Palette.color("000000"))
        let almostBlack = NSColor(srgbRed: 0.0005, green: 0.001, blue: 0.0003, alpha: 1)
        XCTAssertNotEqual(almostBlack, black)
        XCTAssertEqual(Palette.hex(almostBlack), Palette.hex(black))
        XCTAssertFalse(NativeColorWell.needsSync(almostBlack, to: black, active: true))
        XCTAssertTrue(NativeColorWell.needsSync(almostBlack, to: black, active: false))
        XCTAssertTrue(NativeColorWell.needsSync(almostBlack, to: .systemRed, active: true))
        XCTAssertFalse(NativeColorWell.needsSync(black, to: black, active: false))
    }

    func testNativeWellsKeepPreviewChangesInTheDraft() async throws {
        _ = NSApplication.shared
        var plan = Plan()
        plan.name = "Lake 星辰湖 Valley"
        plan.quota = plan.unit.bytes
        plan.groupIDs = ["lake"]
        let model = PreferencesModel()
        model.plans = [plan]
        let session = try XCTUnwrap(model.openEditor())
        defer { model.closeEditor(session) }
        let editor = PlanEditor(model: model, session: session, plan: plan,
                                stamp: model.stamp(plan), page: .colors) {}
        let host = NSHostingView(rootView: editor)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 690),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        defer { window.close() }
        func wells(_ view: NSView) -> [NSColorWell] {
            if let well = view as? NSColorWell { return [well] }
            return view.subviews.flatMap { wells($0) }
        }
        for style in QuotaCore.MenuStyle.allCases {
            model.options.style = style
            for name in [NSAppearance.Name.darkAqua, .aqua] {
                window.appearance = NSAppearance(named: name)
                host.layoutSubtreeIfNeeded()
                XCTAssertFalse(model.bridge.dirty)
            }
        }
        let controls = wells(host)
        XCTAssertEqual(controls.count, 3)
        let well = try XCTUnwrap(controls.first)
        XCTAssertFalse(well.supportsAlpha)
        well.color = .systemRed
        XCTAssertTrue(well.sendAction(well.action, to: well.target))
        let deadline = ContinuousClock.now + .seconds(2)
        while !model.bridge.dirty && ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(model.bridge.dirty)
        XCTAssertNil(model.plans[0].appearance)
    }

    func testProviderSubmissionCannotBeInterruptedByOpeningAnEditor() async throws {
        let model = PreferencesModel()
        let first = try XCTUnwrap(model.openEditor())
        let provider = ProviderSession()
        let plan = Plan()
        model.onProviderHost = { _, _ in "example.test" }
        model.onProviderRead = { _ in ProviderPreview(used: 1, overLimit: false, date: Date()) }
        provider.resolve(model, id: plan.id, stamp: model.stamp(plan))
        await provider.task?.value
        provider.read(model, id: plan.id)
        await provider.task?.value
        XCTAssertFalse(model.bridge.busy)
        XCTAssertTrue(model.bridge.preview)
        provider.apply(model, id: plan.id) { XCTFail("Failed writes must not close the editor") }
        XCTAssertTrue(model.bridge.busy)
        await provider.task?.value
        XCTAssertFalse(model.bridge.busy)
        XCTAssertFalse(model.bridge.preview)
        XCTAssertNotNil(provider.message)
        XCTAssertTrue(model.editor === first)
        model.closeEditor()
        model.bridge.busy = true
        XCTAssertNil(model.openEditor())
        model.bridge.busy = false
        model.bridge.confirming = true
        XCTAssertNil(model.openEditor())
    }

    func testSettingsTargetUsesOnlyMatchingOrLocalResolutionAndIgnoresDeletedPlan() async throws {
        _ = NSApplication.shared
        var plan = Plan()
        plan.name = "Sky"
        plan.quota = plan.unit.bytes
        plan.groupIDs = ["sky"]
        let model = PreferencesModel()
        model.plans = [plan]
        var retries = 0, hosts = 0
        model.onRetry = { retries += 1 }
        model.onProviderHost = { _, _ in hosts += 1; return "example.test" }
        model.onProviderRead = { _ in XCTFail("Navigation must not fetch usage"); throw CancellationError() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.close() }
        for matching in [true, false] {
            let view = PreferencesView(model: model, destination: matching ? .matching(plan.id) : .provider(plan.id))
            let host = NSHostingView(rootView: view)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let deadline = ContinuousClock.now + .seconds(2)
            while (matching ? retries : hosts) == 0 && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(retries, 1)
            XCTAssertEqual(hosts, matching ? 0 : 1)
            XCTAssertFalse(model.bridge.dirty)
            model.closeEditor()
            window.contentView = nil
        }
        _ = PreferencesView(model: model, destination: .matching(UUID()))
        XCTAssertFalse(model.isEditing)
    }
}
