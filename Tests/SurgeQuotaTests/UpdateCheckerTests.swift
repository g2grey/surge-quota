import Foundation
import XCTest
@testable import SurgeQuota

@MainActor
final class UpdateCheckerTests: XCTestCase {
    private final class Fixture {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var file: URL { dir.appendingPathComponent("update-check.json") }
        var date = Date(timeIntervalSince1970: 2_000_000_000)
        var elapsed: TimeInterval = 0
        var requests = 0
        var reply = UpdateResult.release(UpdateVersion("1.10.0")!)

        init() throws {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        deinit { try? FileManager.default.removeItem(at: dir) }

        @MainActor func checker(current: String = "1.9.0") -> UpdateChecker {
            UpdateChecker(directory: dir, currentVersion: current, now: { self.date },
                          elapsed: { self.elapsed }, fetch: { self.requests += 1; return self.reply })
        }

        func advance(_ seconds: TimeInterval) {
            elapsed += seconds
            date.addTimeInterval(seconds)
        }
    }

    private func wait(until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(ready())
    }

    func testOffByDefaultAndWhenDisabledNoCheckOrBackgroundRetry() async throws {
        let f = try Fixture()
        let checker = f.checker()
        checker.checkIfDue()
        checker.checkNow()
        checker.suspend()
        checker.resume()
        XCTAssertEqual(f.requests, 0)
        XCTAssertFalse(checker.checking)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.file.path))
        checker.setEnabled(true)
        try await wait { !checker.checking }
        XCTAssertEqual(f.requests, 1)
        XCTAssertEqual(checker.available, "1.10.0")
        XCTAssertNil(checker.message)
        let attrs = try FileManager.default.attributesOfItem(atPath: f.file.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        checker.setEnabled(false)
        XCTAssertNil(checker.available)
        checker.checkNow()
        checker.resume()
        XCTAssertEqual(f.requests, 1)
        checker.setEnabled(true)
        try await wait { !checker.checking }
        XCTAssertNil(checker.available)
        XCTAssertEqual(f.requests, 1)
        f.advance(86_400)
        checker.checkIfDue()
        try await wait { !checker.checking }
        XCTAssertEqual(f.requests, 2)
        XCTAssertEqual(checker.available, "1.10.0")
        checker.suspend()
    }

    func testManualMergeIgnorePersistAndUpgrade() async throws {
        let f = try Fixture()
        let first = f.checker()
        first.setEnabled(true)
        first.checkNow()
        first.checkNow()
        try await wait { !first.checking }
        XCTAssertEqual(f.requests, 1)
        XCTAssertEqual(first.manualVersion, "1.10.0")
        XCTAssertEqual(first.available, "1.10.0")
        first.ignore("1.10.0")
        XCTAssertNil(first.available)
        first.checkNow()
        try await wait { !first.checking }
        XCTAssertEqual(f.requests, 2)
        XCTAssertEqual(first.manualVersion, "1.10.0")
        XCTAssertNil(first.available)
        first.suspend()
        let second = f.checker()
        second.setEnabled(true)
        try await wait { !second.checking }
        XCTAssertEqual(f.requests, 2)
        XCTAssertNil(second.available)
        second.setEnabled(false)
        second.setEnabled(true)
        second.checkNow()
        try await wait { !second.checking }
        XCTAssertNil(second.available)
        XCTAssertEqual(second.manualVersion, "1.10.0")
        f.reply = .release(try XCTUnwrap(UpdateVersion("1.11.0")))
        second.checkNow()
        try await wait { !second.checking }
        XCTAssertEqual(second.available, "1.11.0")
        second.suspend()
        let third = f.checker(current: "1.11.0")
        third.setEnabled(true)
        try await wait { !third.checking }
        XCTAssertNil(third.available)
        XCTAssertEqual(f.requests, 4)
        third.suspend()
    }

    func testManualRateLimitOfflineAndClockRollback() async throws {
        let f = try Fixture()
        f.reply = .limited(120)
        let checker = f.checker()
        checker.setEnabled(true)
        try await wait { !checker.checking }
        XCTAssertNil(checker.message)
        f.advance(5)
        checker.checkNow()
        try await wait { !checker.checking }
        XCTAssertNotNil(checker.message)
        XCTAssertEqual(f.requests, 1)
        checker.suspend()
        f.date.addTimeInterval(-3600)
        let again = f.checker()
        again.setEnabled(true)
        again.checkNow()
        try await wait { !again.checking }
        XCTAssertEqual(f.requests, 1)
        XCTAssertNotNil(again.message)
        f.advance(86_399)
        again.checkIfDue()
        try await wait { !again.checking }
        XCTAssertEqual(f.requests, 1)
        f.reply = .unavailable
        f.advance(1)
        again.checkIfDue()
        try await wait { !again.checking }
        XCTAssertEqual(f.requests, 2)
        again.checkIfDue()
        again.suspend()
        again.resume()
        try await wait { !again.checking }
        XCTAssertEqual(f.requests, 2)
        again.checkNow()
        try await wait { !again.checking }
        XCTAssertEqual(f.requests, 3)
        XCTAssertNil(again.manualVersion)
        XCTAssertNotNil(again.message)
        again.suspend()
    }

    func testCancelledResponseNeverPublishesAfterReenabling() async throws {
        let f = try Fixture()
        var pending: CheckedContinuation<UpdateResult, Never>?
        let checker = UpdateChecker(directory: f.dir, currentVersion: "1.0.0", fetch: {
            f.requests += 1
            return await withCheckedContinuation { pending = $0 }
        })
        checker.setEnabled(true)
        try await wait { pending != nil }
        checker.checkNow()
        checker.setEnabled(false)
        checker.setEnabled(true)
        pending?.resume(returning: f.reply)
        try await wait { !checker.checking }
        XCTAssertEqual(f.requests, 1)
        XCTAssertNil(checker.available)
        XCTAssertNil(checker.manualVersion)
        checker.suspend()
    }

    func testOnlySafeFieldsPersistedBeforeRequestAndClearOnDisable() async throws {
        let f = try Fixture()
        let checker = UpdateChecker(directory: f.dir, currentVersion: "1.9.0", now: { f.date }, fetch: {
            let state = try? JSONDecoder().decode(UpdateStore.Record.self, from: Data(contentsOf: f.file))
            XCTAssertEqual(state?.lastAttemptAt, f.date)
            f.requests += 1
            return f.reply
        })
        checker.setEnabled(true)
        try await wait { !checker.checking }
        checker.suspend()
        let cached = f.checker()
        cached.setEnabled(true)
        try await wait { !cached.checking }
        XCTAssertEqual(cached.available, "1.10.0")
        XCTAssertEqual(f.requests, 1)
        cached.ignore("1.10.0")
        f.reply = .limited(120)
        cached.checkNow()
        try await wait { !cached.checking }
        cached.setEnabled(false)
        await cached.finishPendingChanges()
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: f.file)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["lastAttemptAt", "ignoredVersion", "rateLimitUntil"])
        let restarted = f.checker()
        restarted.setEnabled(false)
        restarted.suspend()
        restarted.resume()
        restarted.checkIfDue()
        restarted.checkNow()
        XCTAssertFalse(restarted.checking)
        XCTAssertNil(restarted.available)
        XCTAssertEqual(f.requests, 2)
        restarted.setEnabled(true)
        restarted.checkNow()
        try await wait { !restarted.checking }
        XCTAssertNotNil(restarted.message)
        XCTAssertNil(restarted.available)
        XCTAssertEqual(f.requests, 2)
        restarted.suspend()
    }

    func testSleepCancelsAndWallClockJumpDoesNotResetInterval() async throws {
        let f = try Fixture()
        var pending: CheckedContinuation<UpdateResult, Never>?
        let checker = UpdateChecker(directory: f.dir, currentVersion: "1.9.0", now: { f.date },
                                    elapsed: { f.elapsed }, fetch: {
            f.requests += 1
            if f.requests == 1 { return await withCheckedContinuation { pending = $0 } }
            return f.reply
        })
        checker.setEnabled(true)
        try await wait { pending != nil }
        checker.suspend()
        pending?.resume(returning: f.reply)
        f.date.addTimeInterval(172_800)
        checker.checkNow()
        checker.resume()
        try await wait { !checker.checking }
        XCTAssertNil(checker.available)
        XCTAssertEqual(f.requests, 1)
        f.advance(100)
        checker.checkNow()
        try await wait { !checker.checking }
        XCTAssertEqual(f.requests, 2)
        f.advance(86_399)
        checker.checkIfDue()
        try await wait { !checker.checking }
        XCTAssertEqual(f.requests, 2)
        checker.suspend()
        f.advance(1)
        checker.resume()
        try await wait { !checker.checking }
        XCTAssertEqual(f.requests, 3)
        checker.suspend()
    }

    func testReplacingCacheWithLinkPreventsManualRequest() async throws {
        let f = try Fixture()
        let checker = f.checker()
        checker.setEnabled(true)
        try await wait { !checker.checking }
        let old = f.dir.appendingPathComponent("old")
        try FileManager.default.moveItem(at: f.file, to: old)
        let bytes = try Data(contentsOf: old)
        try FileManager.default.createSymbolicLink(at: f.file, withDestinationURL: old)
        checker.checkNow()
        try await wait { !checker.checking }
        XCTAssertEqual(f.requests, 1)
        XCTAssertNotNil(checker.message)
        XCTAssertEqual(try Data(contentsOf: old), bytes)
        checker.suspend()
    }

    func testStartingDisabledDiscardsOldCacheAndDoesNotResetDeadline() async throws {
        let f = try Fixture()
        let first = f.checker()
        first.setEnabled(true)
        try await wait { !first.checking }
        XCTAssertNotNil(first.available)
        first.suspend()
        let fresh = f.checker()
        fresh.setEnabled(false)
        await fresh.finishPendingChanges()
        let disk = try JSONDecoder().decode(UpdateStore.Record.self, from: Data(contentsOf: f.file))
        XCTAssertNil(disk.latestVersion)
        XCTAssertEqual(disk.lastAttemptAt, f.date)
        fresh.setEnabled(true)
        try await wait { !fresh.checking }
        XCTAssertEqual(f.requests, 1)
        XCTAssertNil(fresh.available)
        fresh.suspend()
    }

    func testFailedDisabledCleanupCannotRedisplayCache() async throws {
        let f = try Fixture()
        let first = f.checker()
        first.setEnabled(true)
        try await wait { !first.checking }
        first.suspend()
        let old = f.dir.appendingPathComponent("old")
        try FileManager.default.moveItem(at: f.file, to: old)
        try FileManager.default.createSymbolicLink(at: f.file, withDestinationURL: old)
        let fresh = f.checker()
        fresh.setEnabled(false)
        await fresh.finishPendingChanges()
        try FileManager.default.removeItem(at: f.file)
        try FileManager.default.moveItem(at: old, to: f.file)
        fresh.setEnabled(true)
        try await wait { !fresh.checking }
        XCTAssertNil(fresh.available)
        XCTAssertEqual(f.requests, 1)
        f.reply = .unavailable
        fresh.checkNow()
        try await wait { !fresh.checking }
        XCTAssertNil(fresh.available)
        XCTAssertEqual(f.requests, 2)
        fresh.suspend()
    }

    func testIgnoreVersionFromOpenPanelKeepsNewerReleaseVisible() async throws {
        let f = try Fixture()
        let checker = f.checker()
        checker.setEnabled(true)
        try await wait { !checker.checking }
        let panelVersion = try XCTUnwrap(checker.available)
        f.reply = .release(try XCTUnwrap(UpdateVersion("1.11.0")))
        checker.checkNow()
        try await wait { !checker.checking }
        checker.ignore(panelVersion)
        await checker.finishPendingChanges()
        XCTAssertEqual(checker.available, "1.11.0")
        let disk = try JSONDecoder().decode(UpdateStore.Record.self, from: Data(contentsOf: f.file))
        XCTAssertEqual(disk.ignoredVersion, panelVersion)
        XCTAssertEqual(disk.latestVersion, "1.11.0")
        f.reply = .release(try XCTUnwrap(UpdateVersion(panelVersion)))
        checker.checkNow()
        try await wait { !checker.checking }
        XCTAssertNil(checker.available)
        XCTAssertEqual(checker.manualVersion, panelVersion)
        checker.suspend()
    }

    func testCorruptionMidRunPausesUntilUserRepairsStorage() async throws {
        let f = try Fixture()
        let checker = f.checker()
        checker.setEnabled(true)
        try await wait { !checker.checking }
        let data = try Data(contentsOf: f.file)
        try Data("bad state".utf8).write(to: f.file)
        checker.checkNow()
        try await wait { !checker.checking }
        XCTAssertEqual(f.requests, 1)
        XCTAssertNotNil(checker.message)
        try data.write(to: f.file)
        f.advance(86_400)
        checker.checkIfDue()
        XCTAssertFalse(checker.checking)
        checker.checkNow()
        try await wait { !checker.checking }
        XCTAssertEqual(f.requests, 2)
        XCTAssertEqual(checker.manualVersion, "1.10.0")
        checker.suspend()
    }

    func testCorruptOrUnsafeCacheDoesNotRequestOrOverwriteState() async throws {
        for kind in ["corrupt", "unknown", "badVersion", "fileLink", "hardLink", "directoryLink", "badPermissions"] {
            let f = try Fixture()
            let state = f.dir.appendingPathComponent("state.json")
            let protected = Data("{}".utf8)
            try protected.write(to: state)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: state.path)
            var root = f.dir
            switch kind {
            case "fileLink": try FileManager.default.createSymbolicLink(at: f.file, withDestinationURL: state)
            case "hardLink": try FileManager.default.linkItem(at: state, to: f.file)
            case "directoryLink":
                root = f.dir.appendingPathComponent("symlink")
                try FileManager.default.createSymbolicLink(at: root, withDestinationURL: f.dir)
            case "badPermissions":
                try protected.write(to: f.file)
                try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: f.file.path)
            default:
                let invalid = ["unknown": #"{"random":true}"#,
                               "badVersion": #"{"lastAttemptAt":0,"latestVersion":"v1.2.3"}"#]
                try Data((invalid[kind] ?? "{invalid").utf8).write(to: f.file)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.file.path)
            }
            let checker = UpdateChecker(directory: root, currentVersion: "1.0.0",
                                        fetch: { f.requests += 1; return f.reply })
            checker.setEnabled(true)
            checker.checkNow()
            try await wait { !checker.checking }
            XCTAssertEqual(f.requests, 0, kind)
            XCTAssertNotNil(checker.message)
            XCTAssertEqual(try Data(contentsOf: state), protected)
            checker.suspend()
        }
    }
}
