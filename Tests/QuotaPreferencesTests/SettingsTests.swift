import XCTest
@testable import QuotaPreferences
import QuotaCore

@MainActor
final class SettingsTests: XCTestCase {
    func testOtherPlansConflictDoesNotBelongToEditedPlan() {
        var north = Plan(), lake = Plan(), pine = Plan()
        north.groupIDs = ["a"]
        lake.groupIDs = ["b"]
        pine.groupIDs = ["b"]
        let nodes = [Node(id: "1", name: "N", groups: ["a": "A"]),
                     Node(id: "2", name: "L", groups: ["b": "B"])]
        let plans = [north, lake, pine]
        XCTAssertTrue(MatchPreview(plan: north, others: plans, nodes: nodes).conflicts.isEmpty)
        XCTAssertEqual(MatchPreview(plan: lake, others: plans, nodes: nodes).conflicts, ["2"])
        lake.nodeIDs = ["1"]
        pine.nodeIDs = ["1"]
        XCTAssertTrue(MatchPreview(plan: north, others: [lake, pine], nodes: nodes).conflicts.isEmpty)
    }

    func testEmptyPickerDistinguishesFirstSampleFromConnectionAndSearch() {
        let model = PreferencesModel()
        let plan = Plan()
        let picker = NodePicker(model: model, draft: .constant(PlanDraft(plan)))
        XCTAssertTrue(picker.emptyMessage.contains(tr("连接", "connection")))
        model.plans = [plan]
        XCTAssertTrue(picker.emptyMessage.contains(tr("首次采样", "first successful sample")))
        model.bridge.sampleStatus = .current
        XCTAssertTrue(picker.emptyMessage.contains(tr("连接", "connection")))
        model.nodes = [Node(id: "one", name: "A")]
        XCTAssertEqual(picker.emptyMessage, tr("没有匹配项", "No results"))
    }

    func testRetryTurningOffGivesFeedbackWhenTheInlineWarningIsAlreadyVisible() async {
        let model = PreferencesModel()
        let bridge = model.bridge
        let plan = Plan()
        bridge.automatic = [plan.id]
        bridge.onAutomatic = { id, _, enabled in
            XCTAssertFalse(enabled)
            bridge.paused.insert(id)
            throw StorageError.writeFailed
        }
        let control = StopAutomatic(model: model, bridge: bridge, plan: plan, managing: true)
        await control.revoke()?.value
        XCTAssertTrue(bridge.paused.contains(plan.id))
        XCTAssertNil(bridge.hint)
        await control.revoke()?.value
        XCTAssertTrue(bridge.hint?.contains(tr("重试失败", "Try again later")) == true)
        XCTAssertFalse(bridge.busy)

        bridge.onAutomatic = { id, _, _ in
            bridge.paused.remove(id)
            bridge.automatic.remove(id)
        }
        await control.revoke()?.value
        XCTAssertEqual(bridge.hint, tr("自动校准已关闭", "Automatic adjustments off"))
        XCTAssertFalse(bridge.busy)
    }

    func testWarningsOnlyAskForChangesInTheCurrentTask() {
        var plan = Plan()
        plan.name = "North"
        plan.quota = 100 * plan.unit.bytes
        let model = PreferencesModel()
        model.plans = [plan]
        var draft = PlanDraft(plan)
        func warnings(_ page: PlanEditor.Page, adding: Bool = false, changed: Bool = false) -> [String] {
            PlanEditor.warnings(draft: draft, original: plan, page: page, isNew: adding,
                                model: model, changedCycle: changed, allowance: nil)
        }
        draft.plan.shortName = "N"
        XCTAssertTrue(warnings(.details).isEmpty)
        XCTAssertTrue(warnings(.details, changed: true).isEmpty)
        XCTAssertFalse(warnings(.matching).isEmpty)
        XCTAssertFalse(warnings(.usage, adding: true).isEmpty)
        draft.reading = "20"
        XCTAssertTrue(warnings(.usage).isEmpty)
        draft.limit = "50"
        draft.reading = "0"
        draft.limit = "100"
        XCTAssertTrue(draft.hasChanges(from: plan))
        XCTAssertEqual(draft.used, 0)
        XCTAssertEqual(warnings(.usage).count, 1)
        XCTAssertEqual(warnings(.details).count, 1)
        draft.setRemaining(true)
        draft.reading = "0"
        XCTAssertTrue(warnings(.usage).isEmpty)
    }

    func testLastReadingRemainsVisibleWithoutInventingMatchingData() {
        let model = PreferencesModel()
        var plan = Plan()
        plan.quota = 100 * plan.unit.bytes
        model.usage[plan.id] = 37 * plan.unit.bytes
        for status in [PreferencesBridge.SampleStatus.waiting, .stale] {
            model.bridge.sampleStatus = status
            let summary = model.usageSummary(plan, feedback: false)
            XCTAssertTrue(summary.contains("37"))
            XCTAssertTrue(summary.contains("100"))
            if status == .waiting { XCTAssertFalse(model.matchingSummary(plan).contains("0")) }
        }
        model.bridge.notices[plan.id] = "Check usage"
        XCTAssertEqual(model.usageSummary(plan, feedback: true), "Check usage")
        plan.groupIDs = ["one"]
        let view = AutomaticSection(model: model, bridge: model.bridge, plan: plan, back: {})
        XCTAssertNil(model.bridge.issueAt[plan.id])
        XCTAssertNotNil(view.reason)
        model.bridge.notices.removeAll()
        XCTAssertNil(view.reason)
    }

    func testAutomaticSetupReleasesAfterStaleLookupCancelAndFailedEnable() async throws {
        let model = PreferencesModel()
        var plan = Plan()
        plan.name = "North"
        plan.quota = 100 * plan.unit.bytes
        plan.groupIDs = ["one"]
        model.plans = [plan]
        model.usage[plan.id] = 0
        let setup = AutomaticSetup()
        var cleared = 0
        model.onProviderClear = { cleared += 1 }
        model.onProviderHost = { id, _ in
            model.editVersions[id] = 1
            return "example.invalid"
        }
        await setup.begin(model, id: plan.id)?.value
        XCTAssertNotNil(setup.error)
        XCTAssertFalse(model.isEditing)
        XCTAssertFalse(setup.confirm)
        XCTAssertEqual(cleared, 1)
        model.onProviderHost = { _, _ in "example.invalid" }
        await setup.begin(model, id: plan.id)?.value
        XCTAssertTrue(setup.confirm)
        setup.release(model)
        XCTAssertFalse(model.isEditing)
        XCTAssertFalse(model.bridge.confirming)
        await setup.begin(model, id: plan.id)?.value
        await setup.enable(model, id: plan.id)?.value
        XCTAssertNotNil(setup.error)
        XCTAssertFalse(model.bridge.busy)
        XCTAssertFalse(model.isEditing)
        var enables = 0
        model.bridge.onAutomatic = { _, _, enabled in if enabled { enables += 1 } }
        await setup.begin(model, id: plan.id)?.value
        await setup.enable(model, id: plan.id)?.value
        XCTAssertEqual(enables, 1)
        XCTAssertEqual(cleared, 4)
        XCTAssertNil(setup.error)
        XCTAssertFalse(model.isEditing)
    }

    func testMoreOptionsUsesLocalEligibilityOnly() {
        var plan = Plan()
        XCTAssertFalse(SettingsTarget.more(plan.id).prefersProvider(plan))
        plan.groupIDs = ["sample"]
        XCTAssertTrue(SettingsTarget.more(plan.id).prefersProvider(plan))
        plan.prefixes = ["prefix"]
        XCTAssertFalse(SettingsTarget.more(plan.id).prefersProvider(plan))
        XCTAssertTrue(SettingsTarget.provider(plan.id).prefersProvider(plan))
        XCTAssertFalse(SettingsTarget.manual(plan.id).prefersProvider(plan))
    }

    func testCycleEditedAfterTypingZeroRequiresReentry() {
        var draft = PlanDraft(Plan())
        draft.plan.day = 1
        draft.reading = "0"
        draft.plan.day = 2
        XCTAssertTrue(draft.readingCycleChanged)
        draft.reading = ""
        draft.reading = "0"
        XCTAssertFalse(draft.readingCycleChanged)
    }

    func testWizardValidatesOnlyTheCurrentStepWhenGoingBack() {
        var draft = PlanDraft(Plan())
        draft.plan.name = "North"
        draft.limit = "50"
        draft.reading = "70"
        XCTAssertNotNil(draft.validationError)
        XCTAssertNil(draft.basicsError)
        XCTAssertEqual(draft.reading, "70")
        draft.plan.name = "https://example.invalid"
        XCTAssertNotNil(draft.basicsError)
    }

    func testPreviewIsIndependentOfDirtyDraftAndScopedToSession() throws {
        let model = PreferencesModel()
        let first = try XCTUnwrap(model.openEditor())
        model.report(first, preview: true)
        XCTAssertTrue(model.bridge.preview)
        XCTAssertFalse(model.bridge.dirty)
        model.closeEditor(first)
        XCTAssertFalse(model.bridge.preview)
        let second = try XCTUnwrap(model.openEditor())
        model.report(first, preview: true)
        XCTAssertFalse(model.bridge.preview)
        model.closeEditor(second)
    }
}
