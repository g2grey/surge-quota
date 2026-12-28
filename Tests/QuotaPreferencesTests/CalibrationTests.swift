import QuotaCore
import XCTest
@testable import QuotaPreferences

@MainActor
final class CalibrationTests: XCTestCase {
    private func plan() -> Plan {
        var plan = Plan()
        plan.name = "Bay"
        plan.quota = plan.unit.bytes * 10
        plan.groupIDs = ["group"]
        return plan
    }

    func testQuickDraftConvertsAmountsAndRequiresFreshZeroConfirmation() async {
        let model = PreferencesModel()
        let plan = plan()
        var saved = [Int64]()
        model.onSave = { sent, used, stamp, truncate in
            XCTAssertEqual(plan, sent)
            XCTAssertNotNil(stamp)
            XCTAssertFalse(truncate)
            if let used { saved.append(used) }
        }
        model.beginQuick(plan)
        model.quickDraft?.reading = "11"
        XCTAssertNil(model.submitQuick())
        model.quickDraft?.reading = "0"
        XCTAssertNil(model.submitQuick())
        XCTAssertEqual(model.quickDraft?.confirmZero, true)
        model.quickDraft?.reading = "1"
        XCTAssertEqual(model.quickDraft?.confirmZero, false)
        model.quickDraft?.remaining = true
        XCTAssertEqual(model.quickDraft?.reading, "9")
        model.quickDraft?.reading = "10"
        XCTAssertNil(model.submitQuick())
        XCTAssertTrue(saved.isEmpty)
        let task = model.submitQuick()
        XCTAssertNil(model.submitQuick())
        model.closeQuick()
        XCTAssertEqual(model.quick, plan.id)
        await task?.value
        XCTAssertEqual(saved, [0])
        XCTAssertNil(model.quick)
    }

    func testQuickDraftIsExclusiveAndClosedDraftNeverSaves() async {
        let model = PreferencesModel()
        let plan = plan()
        XCTAssertNotNil(model.openEditor())
        model.beginQuick(plan)
        XCTAssertNil(model.quick)
        model.closeEditor()
        model.beginQuick(plan)
        XCTAssertNil(model.openEditor())
        model.beginQuick(self.plan())
        XCTAssertEqual(model.quick, plan.id)
        model.quickDraft?.reading = "1"
        model.closeQuick()
        XCTAssertNil(model.quick)
        XCTAssertNil(model.submitQuick())
    }

    func testLateEditorExitCannotCancelReopenedPlanOrImport() async throws {
        let model = PreferencesModel()
        var stopped = [String]()
        let old = try XCTUnwrap(model.openEditor())
        old.cancelProvider = { stopped.append("old"); return nil }
        model.closeEditor()
        let active = try XCTUnwrap(model.openEditor())
        active.cancelProvider = { stopped.append("active"); return nil }
        XCTAssertNil(model.openEditor())
        model.closeEditor(old)
        XCTAssertEqual(stopped, ["old"])
        XCTAssertTrue(model.isEditing)
        XCTAssertNotNil(model.cancelProvider)
        model.beginQuick(plan())
        XCTAssertNil(model.quick)
        model.closeEditor(active)
        let importing = try XCTUnwrap(model.openEditor())
        importing.cancelImport = { stopped.append("import"); return nil }
        model.closeEditor(active)
        XCTAssertEqual(stopped, ["old", "active"])
        XCTAssertNotNil(model.cancelImport)
        XCTAssertTrue(model.isEditing)
        model.closeEditor()
        model.closeEditor(importing)
        XCTAssertFalse(model.isEditing)
        XCTAssertNil(model.cancelImport)
        XCTAssertNil(model.cancelProvider)
        XCTAssertEqual(stopped, ["old", "active", "import"])
    }

    func testLowerAllowanceDistinguishesNewCycleAndReplacementUsage() async {
        let original = plan()
        var draft = PlanDraft(original)
        let local = original.unit.bytes * 8
        draft.limit = "9"
        XCTAssertNil(draft.allowanceWarning(previous: local, changedCycle: false))
        draft.limit = "5"
        let truncation = draft.allowanceWarning(previous: local, changedCycle: false)
        XCTAssertNotNil(truncation)
        XCTAssertNil(draft.allowanceWarning(previous: local, changedCycle: true))
        draft.reading = "3"
        let replacement = draft.allowanceWarning(previous: local, changedCycle: false)
        XCTAssertNotNil(replacement)
        XCTAssertNotEqual(truncation, replacement)
        XCTAssertNil(draft.allowanceWarning(previous: local, changedCycle: true))
    }

    func testFailedQuickSavePreservesOpenDraftButClosingShowsFailureOnly() async {
        let model = PreferencesModel()
        let plan = plan()
        model.beginQuick(plan)
        model.quickDraft?.reading = "2"
        await model.submitQuick()?.value
        XCTAssertEqual(model.quickDraft?.reading, "2")
        XCTAssertNotNil(model.quickError)
        let task = model.submitQuick()
        model.closeQuick()
        await task?.value
        XCTAssertNotNil(model.quickError)
        XCTAssertNil(model.quick)
    }

    func testOnlineCheckRequiresAnUnmodifiedGroupOnlyPlan() async {
        let original = plan()
        var draft = PlanDraft(original)
        XCTAssertTrue(draft.canCheckProvider(original))
        draft.limit = "9"
        XCTAssertFalse(draft.canCheckProvider(original))
        draft = PlanDraft(original)
        draft.reading = "0"
        XCTAssertFalse(draft.canCheckProvider(original))
        var manual = original
        manual.nodeIDs.insert("a")
        XCTAssertFalse(PlanDraft(manual).canCheckProvider(manual))
        manual.nodeIDs.removeAll()
        manual.prefixes = ["Test"]
        XCTAssertFalse(PlanDraft(manual).canCheckProvider(manual))
        manual.prefixes = []
        manual.groupIDs.removeAll()
        XCTAssertFalse(PlanDraft(manual).canCheckProvider(manual))
    }

    func testOldManualReadingRequiresClearingBeforeUseInNextPeriod() async throws {
        var plan = plan()
        plan.timeZone = "UTC"
        let old = Date(timeIntervalSince1970: 1_705_320_000)
        let reset = Cycle(plan: plan, at: old).end
        var draft = PlanDraft(plan)
        draft.setReading("0", at: old)
        XCTAssertFalse(draft.staleReading(at: reset.addingTimeInterval(-1)))
        XCTAssertTrue(draft.staleReading(at: reset))
        draft.setUnit(.gb)
        draft.setRemaining(true)
        draft.setReading("1", at: reset)
        XCTAssertTrue(draft.staleReading(at: reset))
        draft.reading = ""
        XCTAssertFalse(draft.staleReading(at: reset))
        draft.setReading("1", at: reset)
        XCTAssertFalse(draft.staleReading(at: reset))
    }

    func testImportUsesFinalResetDayAndRequestStartEvenForInitiallyUnknownDay() async {
        var plan = plan()
        plan.timeZone = "UTC"
        let old = Date(timeIntervalSince1970: 1_705_320_000)
        let source = ImportCandidate(id: "one", plan: plan, matched: 1, used: 1)
        var row = ImportDraft(source, at: old)
        let first = Cycle(plan: plan, at: old).end
        row.day = 2
        XCTAssertFalse(row.staleReading(at: first))
        row.day = 1
        XCTAssertTrue(row.staleReading(at: first))
        XCTAssertNil(row.selection)
        row.draft.reading = ""
        XCTAssertFalse(row.staleReading(at: first))
        XCTAssertNotNil(row.selection)
        row.apply(source, at: old)
        XCTAssertTrue(row.staleReading(at: first))
    }

    func testProviderRequiresExplicitReadAndIgnoresCancelledResults() async throws {
        let model = PreferencesModel()
        let plan = plan()
        let session = ProviderSession()
        let stamp = model.stamp(plan)
        var reads = 0
        model.onProviderHost = { _, _ in "example.test" }
        model.onProviderRead = { _ in
            reads += 1
            return ProviderPreview(used: 4, overLimit: false, date: Date())
        }
        session.read(model, id: plan.id)
        XCTAssertNil(session.task)
        session.resolve(model, id: plan.id, stamp: stamp)
        await session.task?.value
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(session.host, "example.test")
        session.read(model, id: plan.id)
        session.read(model, id: plan.id)
        await session.task?.value
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(session.preview?.used, 4)
        session.cancel(model)
        XCTAssertNil(session.preview)
        session.resolve(model, id: plan.id, stamp: stamp)
        await session.cancel(model)?.value
        XCTAssertNil(session.host)
        XCTAssertNil(session.task)
    }

    func testProviderPreviewOnlyAppliesOnceAndOnlyOnConfirmation() async {
        let model = PreferencesModel()
        let plan = plan()
        let session = ProviderSession()
        var saved: [UUID] = []
        var completed = 0
        model.onProviderHost = { _, _ in "example.test" }
        model.onProviderRead = { _ in
            ProviderPreview(used: plan.quota, overLimit: true, date: Date(), localUsed: 40)
        }
        model.onProviderApply = { saved.append($0) }
        model.usage[plan.id] = 40
        session.resolve(model, id: plan.id, stamp: model.stamp(plan))
        await session.task?.value
        session.read(model, id: plan.id)
        await session.task?.value
        model.usage[plan.id] = 41
        XCTAssertEqual(session.previous, 40)
        XCTAssertEqual(session.preview?.overLimit, true)
        XCTAssertTrue(saved.isEmpty)
        session.apply(model, id: plan.id) { completed += 1 }
        session.apply(model, id: plan.id) { completed += 1 }
        await session.task?.value
        XCTAssertNil(session.preview)
        XCTAssertEqual(completed, 1)
        XCTAssertEqual(saved, [plan.id])
    }

    func testProviderCancellationAfterRequestStartedCannotPublishLateResult() async throws {
        let model = PreferencesModel()
        let plan = plan()
        let session = ProviderSession()
        var clears = 0
        var deferred: CheckedContinuation<ProviderPreview, Never>?
        model.onProviderClear = { clears += 1 }
        model.onProviderHost = { _, _ in "example.test" }
        model.onProviderRead = { _ in await withCheckedContinuation { deferred = $0 } }
        session.resolve(model, id: plan.id, stamp: model.stamp(plan))
        await session.task?.value
        session.read(model, id: plan.id)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while deferred == nil && ContinuousClock.now < deadline { await Task.yield() }
        let pending = try XCTUnwrap(deferred)
        let oldTask = session.cancel(model)
        model.onProviderHost = { _, _ in "new.test" }
        session.resolve(model, id: plan.id, stamp: model.stamp(plan))
        await session.task?.value
        pending.resume(returning: ProviderPreview(used: 10, overLimit: false, date: Date()))
        await oldTask?.value
        XCTAssertEqual(session.host, "new.test")
        XCTAssertNil(session.preview)
        XCTAssertEqual(clears, 1)
    }
}

extension CalibrationTests {
    @MainActor func testAutomaticControlsNeverTrapAnEnabledPlan() {
        var plan = Plan()
        plan.groupIDs = ["g"]
        plan.name = "Lake"
        plan.quota = 500_000_000_000
        var draft = PlanDraft(plan)
        XCTAssertTrue(draft.canEnableAutomatic(plan, host: "test.invalid", calibrated: true))
        XCTAssertFalse(draft.canEnableAutomatic(plan, host: nil, calibrated: true))
        XCTAssertFalse(draft.canEnableAutomatic(plan, host: "test.invalid", calibrated: false))
        draft.reading = "0"
        XCTAssertFalse(draft.canEnableAutomatic(plan, host: "test.invalid", calibrated: true))
        XCTAssertTrue(AutomaticSection.canToggle(enabled: true, eligible: false, saving: false))
        XCTAssertFalse(AutomaticSection.canToggle(enabled: false, eligible: false, saving: false))
    }
}
