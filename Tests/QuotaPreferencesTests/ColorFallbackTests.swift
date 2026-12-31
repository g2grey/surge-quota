import AppKit
import XCTest
import QuotaCore
@testable import QuotaPreferences

@MainActor
final class ColorFallbackTests: XCTestCase {
    func testPreviewReportsOnlyVisibleLowContrastSlots() async {
        var options = Options()
        options.theme = .custom
        options.customColors = PlanAppearance(bar: "FFFFFF", text: "000000")
        let plan = Plan()
        for style in MenuStyle.allCases {
            options.style = style
            let light = ColorPreview(plan: plan, options: options, dark: false)
            XCTAssertEqual(light.substitutedSlots, style == .progress ? [.bar, .menuBar] : [.bar])
            XCTAssertTrue(light.contrastNotice?.contains(ColorSlot.bar.title) == true)
            let dark = ColorPreview(plan: plan, options: options, dark: true)
            XCTAssertEqual(dark.substitutedSlots, [.text])
            XCTAssertEqual(Palette.text(plan, dark: true, options: options), .labelColor)
        }
        XCTAssertNil(plan.appearance)
    }

    func testHiddenMenuBarColorDoesNotTriggerNotice() async {
        var options = Options()
        var plan = Plan()
        plan.appearance = PlanAppearance(menuBar: "000000", followsBar: false)
        let preview = ColorPreview(plan: plan, options: options, dark: true)
        XCTAssertEqual(preview.substitutedSlots, [.menuBar])
        XCTAssertEqual(Palette.bar(plan, menu: true, dark: true), .systemMint)
        XCTAssertNil(ColorPreview(plan: plan, options: options, dark: false).contrastNotice)
        options.style = .stacked
        XCTAssertNil(ColorPreview(plan: plan, options: options, dark: true).contrastNotice)
    }

    func testSystemAndUnparseableColorsAreNotLowContrastWarnings() async {
        let options = Options()
        var plan = Plan()
        for colors in [PlanAppearance(), PlanAppearance(bar: "bad", text: "invalid")] {
            plan.appearance = colors
            for dark in [true, false] {
                XCTAssertNil(ColorPreview(plan: plan, options: options, dark: dark).contrastNotice)
                XCTAssertEqual(Palette.bar(plan, menu: false, dark: dark), .systemTeal)
            }
        }
        plan.appearance = PlanAppearance(bar: "FFFFFF")
        XCTAssertEqual(Palette.bar(plan, menu: false, dark: false, pace: .fast), .systemBrown)
        XCTAssertEqual(Palette.bar(plan, menu: false, dark: false, pace: .fast, warningColors: false), .systemTeal)
    }
}
