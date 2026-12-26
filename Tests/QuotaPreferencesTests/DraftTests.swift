import QuotaCore
import XCTest
@testable import QuotaPreferences

final class DraftTests: XCTestCase {
    private func plan(_ name: String = "Ocean") -> Plan {
        var p = Plan()
        p.name = name
        p.quota = 4 * p.unit.bytes
        p.prefixes = ["North"]
        return p
    }

    func testNewDraftRequiresPositiveQuotaAndNameButCalibrationMayWait() {
        var draft = PlanDraft(Plan())
        XCTAssertNotNil(draft.validationError)
        draft.plan.name = "Ocean"
        draft.limit = "0"
        XCTAssertNotNil(draft.validationError)
        draft.limit = "8"
        XCTAssertNil(draft.validationError)
        XCTAssertNil(draft.used)
        draft.reading = "0"
        XCTAssertEqual(draft.used, 0)
    }

    func testRemainingSwitchAndUnitConversionAreLossless() {
        var draft = PlanDraft(plan())
        draft.reading = "1.125"
        let old = draft.used
        draft.setRemaining(true)
        XCTAssertEqual(draft.reading, "2.875")
        draft.setUnit(.gb)
        XCTAssertEqual(draft.value.quota, 4_294_967_296)
        XCTAssertEqual(draft.used, old)
        draft.setUnit(.gib)
        draft.setRemaining(false)
        XCTAssertEqual(draft.reading, "1.125")
    }

    func testInvalidReadingDoesNotBecomeACalibration() {
        var draft = PlanDraft(plan())
        for text in ["-1", "abc", "5"] {
            draft.reading = text
            XCTAssertNil(draft.used)
            XCTAssertNotNil(draft.validationError)
        }
        draft.reading = "4"
        draft.setRemaining(true)
        XCTAssertEqual(draft.used, draft.value.quota)
        draft.reading = "4"
        XCTAssertEqual(draft.used, 0)
    }

    func testRulesAreTrimmedAndDeduplicated() {
        var draft = PlanDraft(plan())
        draft.prefixes = "  First, Second， First  \n   Third"
        XCTAssertEqual(draft.value.prefixes, ["First", "Second", "Third"])
        draft.prefixes = "https://invalid.test"
        XCTAssertNotNil(draft.validationError)
    }

    func testOverlapsAndConflictsAreVisibleBeforeSaving() {
        var edited = plan()
        edited.groupIDs = ["one"]
        var other = plan("Lake")
        other.prefixes = ["South"]
        let nodes = [
            Node(id: "a", name: "North A", groups: ["one": "Auto"]),
            Node(id: "b", name: "South B", groups: ["one": "Auto"]),
            Node(id: "c", name: "East C")
        ]
        let preview = MatchPreview(plan: edited, others: [other], nodes: nodes)
        XCTAssertEqual(preview.matched, ["a"])
        XCTAssertEqual(preview.duplicates, ["a"])
        XCTAssertEqual(preview.conflicts, ["b"])
        XCTAssertEqual(preview.unmatched, ["c"])
    }

    func testTakingOwnershipIsVisibleBeforeCommit() {
        let other = plan()
        let nodes = [Node(id: "a", name: "North A")]
        var manual = plan("Lake")
        manual.prefixes = []
        manual.nodeIDs = ["a"]
        let preview = MatchPreview(plan: manual, others: [other], nodes: nodes)
        XCTAssertEqual(preview.reassigned, ["a"])
        XCTAssertEqual(preview.matched, ["a"])
        XCTAssertTrue(preview.conflicts.isEmpty)
        let unchanged = MatchPreview(plan: manual, others: [other, manual], nodes: nodes)
        XCTAssertTrue(unchanged.reassigned.isEmpty)
    }
}
