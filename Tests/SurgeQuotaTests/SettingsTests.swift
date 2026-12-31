import AppKit
@testable import QuotaPreferences
import XCTest
@testable import SurgeQuota
import QuotaCore

@MainActor
final class SettingsTests: XCTestCase {
    func testStaleLocalCheckReturnsRetryablePlanError() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let owner = Controller()
        try await owner.attach(file: StateFile(directory: folder), directory: folder)
        defer { owner.stopServices() }
        let missing = Plan()
        do {
            _ = try await owner.preferences.onProviderHost(missing.id, owner.preferences.stamp(missing))
            XCTFail("A missing plan cannot resolve a source")
        } catch let error as UserError {
            XCTAssertEqual(error.code, .stale)
        }
        do {
            try await owner.preferences.bridge.onAutomatic(missing.id, owner.preferences.stamp(missing), true)
            XCTFail("A missing plan cannot receive a grant")
        } catch let error as UserError {
            XCTAssertEqual(error.code, .stale)
            XCTAssertNotEqual(error.localizedDescription, AutomaticCoordinator.changed)
        }
    }

    func testUnexpectedWindowCloseClearsNonEditorConfirmationOnly() {
        _ = NSApplication.shared
        let owner = Controller()
        let window = owner.prepareSettingsWindow(.plans)
        let bridge = owner.preferences.bridge
        let id = UUID()
        bridge.paused = [id]
        bridge.confirming = true
        XCTAssertFalse(owner.windowShouldClose(window))
        owner.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
        XCTAssertFalse(bridge.confirming)
        XCTAssertEqual(bridge.paused, [id])
        XCTAssertEqual(owner.access.quit, .confirm)
    }

    func testDelayedCloseCannotHideReopenedSettings() {
        var lifecycle = SettingsLifecycle()
        lifecycle.open()
        let close = lifecycle.close()
        XCTAssertTrue(lifecycle.shouldHide(close))
        lifecycle.open()
        XCTAssertFalse(lifecycle.shouldHide(close))
        let next = lifecycle.close()
        XCTAssertFalse(lifecycle.shouldHide(close))
        XCTAssertTrue(lifecycle.shouldHide(next))
    }

    func testQuitAcknowledgementCoversOnlyTheSamePausedPlans() {
        let owner = Controller()
        let paused: Set<UUID> = [UUID()]
        let bridge = owner.preferences.bridge
        bridge.paused = paused
        XCTAssertTrue(owner.needsQuitConfirmation(acknowledged: nil))
        XCTAssertFalse(owner.needsQuitConfirmation(acknowledged: paused))
        bridge.dirty = true
        XCTAssertTrue(owner.needsQuitConfirmation(acknowledged: paused))
        bridge.dirty = false
        bridge.preview = true
        XCTAssertTrue(owner.needsQuitConfirmation(acknowledged: paused))
        bridge.preview = false
        bridge.paused = [UUID()]
        XCTAssertTrue(owner.needsQuitConfirmation(acknowledged: paused))
    }

    func testCloseShortcutIgnoresHiddenWindow() {
        _ = NSApplication.shared
        let owner = Controller()
        let window = owner.prepareSettingsWindow(.plans)
        defer { window.close() }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFront(nil)
        window.orderOut(nil)
        owner.closeTopWindow()
        XCTAssertNotNil(window.contentViewController)
    }

    func testQuitRisksAndWriteBarrier() {
        var access = MenuAccess()
        access.preview = true
        XCTAssertEqual(access.quit, .confirm)
        access.preview = false
        access.paused = true
        XCTAssertEqual(access.quit, .confirm)
        access.busy = true
        XCTAssertEqual(access.quit, .blocked)
    }

    func testPausedGrantDoesNotStealQuickDraftOnQuit() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let owner = Controller()
        try await owner.attach(file: StateFile(directory: folder), directory: folder)
        defer { owner.stopServices() }
        owner.preferences.bridge.paused = [UUID()]
        owner.beginQuick(Plan())
        owner.preferences.quickDraft?.reading = "3."
        XCTAssertEqual(owner.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertTrue(owner.quittingWithPause)
        owner.resolvePending(discard: false)
        XCTAssertEqual(owner.preferences.quickDraft?.reading, "3.")
        XCTAssertEqual(owner.preferences.bridge.paused.count, 1)
    }
}
