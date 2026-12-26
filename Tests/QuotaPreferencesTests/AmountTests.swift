import XCTest
@testable import QuotaPreferences

final class AmountTests: XCTestCase {
    func testAmountsRetainEveryByteWhenChangingDisplayUnits() {
        for factor: Int64 in [1_000_000_000, 1_073_741_824] {
            for bytes: Int64 in [0, 1, 2_500, 987_654_321, 42_000_000_001, .max] {
                let text = Amount.text(bytes, factor: factor)
                XCTAssertEqual(Amount.bytes(text, factor: factor), bytes, text)
            }
        }
    }

    func testFractionsAndExplicitZero() {
        XCTAssertEqual(Amount.bytes(" 1.25 ", factor: 1_073_741_824), 1_342_177_280)
        XCTAssertEqual(Amount.bytes(".25", factor: 1_000_000_000), 250_000_000)
        XCTAssertEqual(Amount.bytes("0", factor: 1_000_000_000), 0)
        XCTAssertEqual(Amount.bytes("0.0000000005", factor: 1_000_000_000), 1)
        XCTAssertEqual(Amount.text(2_500_000_000, factor: 1_000_000_000), "2.5")
    }

    func testMalformedAndOverflowingAmountsNeverSilentlyResetUsage() {
        for text in ["", "   ", ".", "-0", "-1", "1...", "12 GB", "0x1", "1e6", "inf", "NaN",
                     "1.2.3", "0.00000000001", "9223372036.854775808", String(repeating: "9", count: 90)] {
            XCTAssertNil(Amount.bytes(text, factor: 1_000_000_000), text)
        }
    }
}
