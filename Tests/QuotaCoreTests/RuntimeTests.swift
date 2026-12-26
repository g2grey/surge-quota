import Foundation
import XCTest
@testable import QuotaCore

final class RuntimeTests: XCTestCase {
    func testOnlyRecognizedSpeedChangesFrequencyAndRequires15SecondsToCool() {
        var rate = RefreshRate()
        rate.update(["outside": 100_000_000], owners: ["p"], at: 0)
        XCTAssertEqual(rate.interval, 60)
        rate.update(["p": 1_000_000], owners: ["p"], at: 2)
        XCTAssertEqual(rate.interval, 5)
        rate.update(["p": 0], owners: ["p"], at: 10)
        rate.update([:], owners: ["p"], at: 24)
        XCTAssertEqual(rate.interval, 5)
        rate.update([:], owners: ["p"], at: 25)
        XCTAssertEqual(rate.interval, 60)
    }

    func testNeverShowFalseExhaustionOrFakeQuota() {
        XCTAssertEqual(QuotaText.percent(nil), "—")
        XCTAssertEqual(QuotaText.percent(0), "0%")
        XCTAssertEqual(QuotaText.percent(0.00001), "<1%")
        XCTAssertEqual(QuotaText.percent(0.5), "50%")
        XCTAssertEqual(QuotaText.percent(1), "100%")
    }

    func testMenuOrderAndAliases() {
        var a = Plan(); a.name = "North"
        var b = Plan(); b.name = "Lake"; b.shortName = "LK"
        var c = Plan(); c.name = "South"; c.pinned = false
        var d = Plan(); d.name = "West"
        XCTAssertEqual(QuotaText.visible([c, b, a, d]).map(\.id), [b.id,a.id,d.id])
        XCTAssertEqual(QuotaText.label(b, style: .initials), "LK")
        XCTAssertEqual(QuotaText.label(a, style: .initials), "N")
        XCTAssertTrue(QuotaText.visible([]).isEmpty)
    }

    func testStoreRestoresSettingsAndRejectsSecondWriter() throws {
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try StateFile(directory: dir)
        var state = try store.load()
        state.options.style = .stacked
        try store.save(state)
        XCTAssertEqual(try store.load().options.style, .stacked)
        XCTAssertThrowsError(try StateFile(directory: dir))
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("state.json").path)
        XCTAssertEqual((mode[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testPreservesCorruptOrFutureState() throws {
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try StateFile(directory: dir)
        let file = dir.appendingPathComponent("state.json")
        for malformed in ["{","{\"version\":999,\"ledger\":{},\"options\":{}}"] {
            let raw = Data(malformed.utf8)
            try raw.write(to: file)
            XCTAssertThrowsError(try store.load())
            XCTAssertEqual(try Data(contentsOf: file), raw)
        }
    }

    func testRefusesSymlinkStateFile() throws {
        let dir = temporary()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try StateFile(directory: dir)
        let target = dir.appendingPathComponent("other")
        try Data([42]).write(to: target)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("state.json"), withDestinationURL: target)
        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.save(AppState()))
        XCTAssertEqual(try Data(contentsOf: target), Data([42]))
    }

    private func temporary() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }
}
