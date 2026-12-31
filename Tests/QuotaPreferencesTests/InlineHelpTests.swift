import QuotaCore
import XCTest
@testable import QuotaPreferences

@MainActor
final class InlineHelpTests: XCTestCase {
    func testLateDismissalCannotCloseAnotherHintOrExitTheEditor() async {
        let help = HelpPresentation()
        let rules = help.presentation(for: .matching)
        let connection = help.presentation(for: .connection(installationOnly: false))
        var exits = 0
        rules.wrappedValue.toggle()
        XCTAssertTrue(rules.wrappedValue)
        connection.wrappedValue.toggle()
        XCTAssertFalse(rules.wrappedValue)
        rules.wrappedValue = false
        XCTAssertTrue(connection.wrappedValue)
        help.cancel { exits += 1 }
        XCTAssertFalse(connection.wrappedValue)
        XCTAssertEqual(exits, 0)
        help.cancel { exits += 1 }
        XCTAssertEqual(exits, 1)
    }

    func testTogglingAndDismissingHelpDoNotChangeAnotherWindow() async {
        let first = HelpPresentation()
        let second = HelpPresentation()
        let reading = first.presentation(for: .usage)
        let other = second.presentation(for: .usage)
        reading.wrappedValue.toggle()
        XCTAssertFalse(other.wrappedValue)
        other.wrappedValue.toggle()
        reading.wrappedValue.toggle()
        XCTAssertFalse(reading.wrappedValue)
        XCTAssertTrue(other.wrappedValue)
    }

    func testThresholdExampleOnlyAppliesToTheDefault() async {
        for points in [1, 10, 50, 80, 99, 100] {
            for warnings in [true, false] {
                let text = HelpTopic.pace(points, warnings: warnings).text
                XCTAssertTrue(text.contains(String(points)))
                XCTAssertEqual(text.contains("50%") && text.contains("40%"), points == 10)
                XCTAssertEqual(text.contains(tr("一半阈值", "half the threshold")), warnings)
                XCTAssertEqual(text.contains(tr("还有余额", "while data remains")), points == 100)
            }
        }
    }
}
