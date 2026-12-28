import QuotaCore
import XCTest
@testable import QuotaPreferences

final class ImportDraftTests: XCTestCase {
    private let nodes = [
        Node(id: "a", name: "East 1", groups: ["one": "Coast", "mix": "Auto"]),
        Node(id: "b", name: "West 2", groups: ["two": "Grove", "mix": "Auto"])
    ]

    private func source(_ id: String = "one", count: Int = 1, quota: Int64 = 0,
                        used: Int64? = nil, failed: Bool = false) -> ImportCandidate {
        var p = Plan()
        p.name = "Plan " + id
        p.groupIDs = [id]
        p.quota = quota
        return ImportCandidate(id: id, plan: p, matched: count, canFetch: true, used: used, failed: failed)
    }

    func testUnknownDayRequiresChoiceAndBlankUsageStaysUnknown() throws {
        var row = ImportDraft(source())
        XCTAssertNil(row.selection)
        row.draft.limit = "8"
        XCTAssertNil(row.selection)
        row.day = 31
        let output = try XCTUnwrap(row.selection)
        XCTAssertEqual(output.plan.day, 31)
        XCTAssertEqual(output.plan.quota, 8 * VolumeUnit.gib.bytes)
        XCTAssertNil(output.used)
        row.draft.reading = "0"
        XCTAssertEqual(row.selection?.used, 0)
        row.draft.reading = "9"
        XCTAssertNil(row.selection)
        row.draft.reading = ""
        row.selected = false
        XCTAssertNil(row.selection)
    }

    func testFixedDaysDoNotRequireMonthlyDayAndUseFinalResetForStaleData() throws {
        let boundary = try Date("2024-02-29T03:30:00Z", strategy: .iso8601)
        var row = ImportDraft(source(quota: 100, used: 4), at: boundary.addingTimeInterval(-1))
        row.draft.plan.timeZone = "Asia/Shanghai"
        row.draft.plan.hour = 11
        row.draft.plan.minute = 30
        row.draft.plan.fixedReset = FixedReset(days: 30, year: 2024, month: 3, day: 30)
        XCTAssertFalse(row.staleReading(at: boundary.addingTimeInterval(-1)))
        XCTAssertTrue(row.staleReading(at: boundary))
        row.draft.reading = ""
        let plan = try XCTUnwrap(row.selection?.plan)
        XCTAssertEqual(plan.fixedReset?.days, 30)
        XCTAssertEqual(plan.timeZone, "Asia/Shanghai")
        XCTAssertEqual(Cycle(plan: plan, at: boundary).start, boundary)
        row.draft.plan.fixedReset?.days = 0
        XCTAssertNotNil(row.draft.validationError)
        XCTAssertNil(row.selection)
        row.draft.plan.fixedReset = nil
        XCTAssertNil(row.selection)
        row.day = 31
        XCTAssertNotNil(row.selection)
    }

    func testNameOnlyLinkRequiresExplicitSelectionEvenWhenAllFieldsAreReady() throws {
        for ids: Set<String> in [["a"], ["a", "b"]] {
            var preview = source(count: ids.count, quota: 100, used: 12)
            preview.plan.groupIDs = []
            preview.plan.nodeIDs = ids
            var row = ImportDraft(preview)
            row.day = 3
            XCTAssertFalse(row.selected)
            XCTAssertNil(row.selection)
            row.selected = true
            XCTAssertEqual(row.selection?.confirmedNameMatch, true)
            XCTAssertEqual(row.selection?.plan.nodeIDs, ids)
            XCTAssertEqual(row.selection?.used, 12)
            row.selected = false
            XCTAssertNil(row.selection)
        }
        XCTAssertTrue(ImportDraft(source()).selected)
    }

    func testOneTimeReadRetainsNameDayUnitAndExactBytes() throws {
        var row = ImportDraft(source())
        row.draft.plan.name = "My plan"
        row.draft.setUnit(.gb)
        row.day = 17
        let quota: Int64 = 4_294_967_296
        let used: Int64 = 699_765_412
        row.apply(source(quota: quota, used: used))
        let item = try XCTUnwrap(row.selection)
        XCTAssertEqual(item.sourceID, "one")
        XCTAssertEqual(item.plan.name, "My plan")
        XCTAssertEqual(item.plan.groupIDs, ["one"])
        XCTAssertEqual(item.plan.day, 17)
        XCTAssertEqual(item.plan.quota, quota)
        XCTAssertEqual(item.plan.unit, .gb)
        XCTAssertEqual(item.used, used)
        row.apply(source(failed: true))
        XCTAssertTrue(row.failed)
        XCTAssertEqual(row.selection?.used, used)
        row.apply(source("two", quota: 300, used: 8))
        XCTAssertEqual(row.selection?.used, used)
    }

    func testManualValuesSurviveReadAndCappedUsageDisplaysExhausted() throws {
        let quota = 3 * VolumeUnit.gib.bytes
        var row = ImportDraft(source())
        row.day = 2
        row.draft.limit = "9"
        row.draft.reading = "0"
        row.apply(source(quota: quota, used: quota))
        XCTAssertEqual(row.selection?.plan.quota, 9 * VolumeUnit.gib.bytes)
        XCTAssertEqual(row.selection?.used, 0)
        var exhausted = ImportDraft(source(quota: quota, used: quota))
        exhausted.day = 2
        XCTAssertTrue(exhausted.exhausted)
        XCTAssertEqual(exhausted.selection?.used, quota)
    }

    func testRefusesUnmatchedExistingAndConflictingSources() {
        let coast = source()
        var manual = Plan()
        manual.name = "Existing"
        manual.prefixes = ["East"]
        XCTAssertFalse(ImportDraft(source(count: 0)).selected)
        XCTAssertTrue(ImportDraft(coast).overlaps([manual], nodes: nodes))
        XCTAssertTrue(ImportDraft(coast).overlaps([coast.plan], nodes: []))
        XCTAssertFalse(ImportDraft(source("two")).overlaps([manual], nodes: nodes))
        XCTAssertTrue(ImportDraft(source("mix")).overlaps([coast.plan], nodes: nodes))
        var direct = Plan()
        direct.nodeIDs = ["a"]
        XCTAssertTrue(ImportDraft(coast).overlaps([direct], nodes: nodes))
        XCTAssertFalse(ImportDraft(coast).overlaps([source("two").plan], nodes: nodes))
    }

    func testCondensedReadingsOnlyAffectPresentation() {
        let exact = Amount.text(120_123_456_789, factor: VolumeUnit.gb.bytes)
        XCTAssertEqual(ImportDraft.display(exact, in: .gb), "120.12")
        XCTAssertEqual(ImportDraft.display("0.000000001", in: .gb), "<0.01")
        XCTAssertEqual(ImportDraft.display("0", in: .gb), "0")
        XCTAssertEqual(ImportDraft.display("", in: .gb), "")
        XCTAssertEqual(ImportDraft.display("-1", in: .gib), "-1")
    }

    func testImportErrorsDoNotEchoCredentialsAndAreActionable() {
        let messages = [ImportError.invalidLink, .mismatch, .changedSource, .conflict, .unavailable]
            .map { ImportDraft.message(for: $0) }
        XCTAssertEqual(Set(messages).count, messages.count)
        let failure = URLError(.cannotConnectToHost, userInfo: [NSLocalizedDescriptionKey: "https://invalid.test/private"])
        XCTAssertFalse(ImportDraft.message(for: failure).contains("private"))
    }
}

extension ImportDraftTests {
    func testUsageSuggestionIsVisibleBeforeAllowanceIsKnownOrCorrected() {
        let remaining = TextUsage(remaining: TextAmount(number: "80", unit: "GiB"))
        var used = TextUsage()
        used.used = TextAmount(number: "20", unit: "GiB")
        var directions = TextUsage()
        directions.upload = TextAmount(number: "5", unit: "GiB")
        directions.download = TextAmount(number: "15", unit: "GiB")
        for suggestion in [remaining, used, directions] {
            var item = source()
            item.suggestion = suggestion
            var row = ImportDraft(item)
            XCTAssertTrue(row.showsTextSuggestion)
            row.fillText()
            XCTAssertTrue(row.draft.reading.isEmpty)
            row.draft.limit = "10"
            XCTAssertTrue(row.showsTextSuggestion)
            row.fillText()
            XCTAssertTrue(row.draft.reading.isEmpty)
            row.draft.limit = "100"
            XCTAssertNil(row.draft.used)
            row.fillText()
            XCTAssertEqual(row.draft.used, 20 << 30)
            XCTAssertFalse(row.showsTextSuggestion)
            row.draft.reading = "0"
            row.draft.limit = ""
            XCTAssertFalse(row.showsTextSuggestion)
        }
    }

    func testAllowanceOnlySuggestionDisappearsOnceFilled() {
        var item = source()
        var suggestion = TextUsage()
        suggestion.total = TextAmount(number: "100", unit: "GiB")
        item.suggestion = suggestion
        var row = ImportDraft(item)
        XCTAssertTrue(row.showsTextSuggestion)
        row.fillText()
        XCTAssertFalse(row.showsTextSuggestion)
        XCTAssertEqual(row.draft.value.quota, 100 << 30)
        XCTAssertNil(row.draft.used)
    }

    func testTextNeedsExplicitFillAndPreservesZero() {
        var item = source(quota: 100 << 30)
        item.suggestion = TextUsage(remaining: TextAmount(number: "80", unit: "GiB"))
        var row = ImportDraft(item)
        XCTAssertNil(row.draft.used)
        XCTAssertTrue(row.showsTextSuggestion)
        row.fillText()
        XCTAssertEqual(row.draft.used, 20 << 30)
        row.draft.reading = "0"
        XCTAssertFalse(row.showsTextSuggestion)
        row.fillText()
        XCTAssertEqual(row.draft.used, 0)
    }
}

extension ImportDraftTests {
    func testFillAllowanceThenRemainingRequiresTwoActions() {
        var item = source()
        var suggestion = TextUsage(remaining: TextAmount(number: "80", unit: "GiB"))
        suggestion.total = TextAmount(number: "100", unit: "GiB")
        item.suggestion = suggestion
        var row = ImportDraft(item)
        XCTAssertTrue(row.draft.limit.isEmpty)
        XCTAssertTrue(row.showsTextSuggestion)
        row.fillText()
        XCTAssertEqual(row.draft.value.quota, 100 << 30)
        XCTAssertNil(row.draft.used)
        row.fillText()
        XCTAssertEqual(row.draft.used, 20 << 30)
        row.draft.reading = "0"
        row.fillText()
        XCTAssertEqual(row.draft.used, 0)
    }
}
