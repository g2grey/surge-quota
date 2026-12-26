import AppKit
import SwiftUI
import XCTest
import QuotaCore
@testable import QuotaPreferences

@MainActor
final class ThemeTests: XCTestCase {
    func testNewAndUpgradedThemeDefaultsAndDefensiveDecoding() async throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        XCTAssertEqual(Options().theme, .celadon)
        let original = try encoder.encode(Options())
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String:Any])
        for value in [nil, "future"] {
            fields["theme"] = value
            fields["themeSlots"] = ["invalid": 900]
            fields["customColors"] = ["bar": "ABCD", "darkBar": "Z"]
            let old = try decoder.decode(Options.self, from: JSONSerialization.data(withJSONObject: fields))
            XCTAssertEqual(old.theme, .system)
            XCTAssertEqual(old.customColors, PlanAppearance())
            XCTAssertEqual(Palette.bar(Plan(), menu: true, dark: true, options: old), .systemMint)
        }
    }

    func testStableSlotsAcrossReorderDeleteAndRestart() async throws {
        var options = Options()
        let plans = [Plan(), Plan(), Plan()]
        options.syncThemeSlots(plans)
        XCTAssertEqual(plans.map { options.themeSlot(for: $0.id) }, [0, 1, 2])
        options.syncThemeSlots(plans.reversed())
        options.theme = .dusk
        options = try JSONDecoder().decode(Options.self, from: JSONEncoder().encode(options))
        XCTAssertEqual(plans.map { options.themeSlot(for: $0.id) }, [0, 1, 2])
        let next = [plans[2], plans[0], Plan()]
        options.syncThemeSlots(next)
        XCTAssertEqual(next.map { options.themeSlot(for: $0.id) }, [2, 0, 1])
        options.syncThemeSlots(next + [Plan(), Plan(), Plan()])
        XCTAssertEqual(next.map { options.themeSlot(for: $0.id) }, [2, 0, 1])
    }

    func testDynamicColorsAndDetachedPlanStayStable() async throws {
        _ = NSApplication.shared
        var options = Options()
        var plans = [Plan(), Plan(), Plan()]
        options.syncThemeSlots(plans)
        for theme in [ColorTheme.celadon, .tide, .dusk] {
            options.theme = theme
            for dark in [true, false] {
                let colors = plans.map { Palette.hex(Palette.bar($0, menu: false, dark: dark, options: options)) }
                XCTAssertEqual(Set(colors).count, theme == .celadon ? 1 : 3)
                for (index, plan) in plans.enumerated() {
                    XCTAssertEqual(colors[index], options.colors(for: plan.id).panelColor(dark: dark))
                    XCTAssertEqual(Palette.text(plan, dark: dark, options: options), .labelColor)
                    XCTAssertEqual(Palette.hex(Palette.bar(plan, menu: true, dark: dark, options: options)), colors[index])
                }
            }
        }
        ColorSlot.text.set("FFFFFF", on: &plans[1], options: options)
        let saved = try JSONDecoder().decode(Plan.self, from: JSONEncoder().encode(plans[1]))
        options.theme = .custom
        options.customColors = PlanAppearance(bar: "087F7C", menuBar: "7659AF", followsBar: false)
        XCTAssertEqual(Palette.hex(Palette.bar(saved, menu: true, dark: false, options: options)), "A35A77")
        XCTAssertEqual(Palette.hex(Palette.bar(saved, menu: true, dark: true, options: options)), "E79BB5")
        XCTAssertEqual(Palette.hex(Palette.bar(plans[2], menu: true, dark: false, options: options)), "7659AF")
        ColorSlot.bar.set(nil, on: &plans[1], options: options)
        XCTAssertEqual(Palette.bar(plans[1], menu: true, dark: true, options: options), .systemMint)
        ColorSlot.bar.set("007177", on: &plans[1], options: options)
        XCTAssertNil(plans[1].appearance?.darkBar)
        plans[1].appearance = nil
        XCTAssertEqual(Palette.hex(Palette.bar(plans[1], menu: true, dark: false, options: options)), "7659AF")
    }

    func testHEXEntryIsExact() async {
        for input in [" #08Bf7C\n", "08bf7c", "08BF7C"] {
            XCTAssertEqual(Palette.parse(input), "08BF7C")
        }
        for bad in ["", "#", "FFF", "＃aabbcc", "0x112233", "01234567", "#12hg00", "##FFFFFF"] {
            XCTAssertNil(Palette.parse(bad))
        }
    }

    func testEditorShortcutsApplyOnlyValidDraftsAndEscapeCancels() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 370),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        defer { window.close() }
        // Send only to this offscreen view, never to the system event queue.
        func press(_ view: some View, enter: Bool) throws {
            let host = NSHostingView(rootView: view)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let key = enter ? "\r" : "\u{1b}"
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: enter ? 36 : 53))
            _ = host.performKeyEquivalent(with: event)
        }
        var options = Options()
        options.customColors = PlanAppearance(bar: "087F7C", darkBar: "58D6BD")
        var colors: [PlanAppearance?] = []
        var values: [String?] = []
        for enter in [true, false] {
            try press(CustomThemeEditor(options: options) { colors.append($0) }, enter: enter)
            try press(HexEditor(title: "HEX", hex: "087f7c") { values.append($0) }, enter: enter)
        }
        try press(HexEditor(title: "HEX", hex: "abc") { values.append($0) }, enter: true)
        XCTAssertEqual(colors, [options.customColors, nil])
        XCTAssertEqual(values, ["087F7C", nil])
    }
}
