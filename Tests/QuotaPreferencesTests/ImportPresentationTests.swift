import QuotaCore
import XCTest
@testable import QuotaPreferences

final class ImportPresentationTests: XCTestCase {
    func testFooterOnlyOffersFetchWhenItCanResolveTheMissingAllowances() {
        var first = ImportDraft(ImportCandidate(id: "lake", plan: Plan(), matched: 1, canFetch: true))
        let second = ImportDraft(ImportCandidate(id: "hill", plan: Plan(), matched: 1))
        let readable: Set<String> = [first.id]
        let manual = tr("请填写总额度", "Enter the allowance")
        XCTAssertEqual(ImportMethod.local.missingFieldHint(for: [first], readable: readable),
                       tr("请读取或填写总额度", "Fetch or enter the allowance"))
        XCTAssertEqual(ImportMethod.link.missingFieldHint(for: [first], readable: readable), manual)
        XCTAssertEqual(ImportMethod.local.missingFieldHint(for: [first, second], readable: readable), manual)
        first.draft.limit = "80"
        XCTAssertEqual(ImportMethod.local.missingFieldHint(for: [first, second], readable: readable), manual)
        XCTAssertEqual(ImportMethod.local.missingFieldHint(for: [first], readable: readable),
                       tr("请设置重置周期", "Choose a reset cycle"))
        first.day = 1
        XCTAssertNil(ImportMethod.local.missingFieldHint(for: [first], readable: readable))
        XCTAssertNil(ImportMethod.link.missingFieldHint(for: [], readable: []))
    }

    @MainActor
    func testRemainingDoesNotImplySubtractionWhenUsageIsKnown() async {
        var text = TextUsage(remaining: TextAmount(number: "80", unit: "GiB"))
        func preview() -> TextSuggestion {
            TextSuggestion(suggestion: text, quota: 100 << 30, unit: .gib) { XCTFail("Preview must not fill fields") }
        }
        XCTAssertEqual(preview().formula, tr("已用 = 总额 − 剩余", "Used = allowance − remaining"))
        text.upload = TextAmount(number: "3", unit: "GiB")
        text.download = TextAmount(number: "17", unit: "GiB")
        XCTAssertEqual(preview().formula, tr("已用 = 上传 + 下载", "Used = upload + download"))
        text.used = TextAmount(number: "20", unit: "GiB")
        XCTAssertNil(preview().formula)
    }
}
