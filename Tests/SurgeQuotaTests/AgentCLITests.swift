import Foundation
import XCTest
import QuotaCore
@testable import SurgeQuota

@MainActor
final class AgentCLITests: XCTestCase {
    private let status = ["status", "--json"]
    private let token = "temporary-test-token"
    private func directory() -> URL {
        // Keep the test socket within Darwin's sun_path limit.
        URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
    }

    private func fixture() throws -> (AppState, Plan) {
        var plan = Plan()
        plan.name = "Sky"
        plan.prefixes = ["sensitive-prefix"]
        plan.quota = 1000
        var state = AppState()
        state.options.cliWrite = true
        let now = Date()
        let sample = Sample(date: now, nodes: [], counters: [:])
        try state.ledger.save(plan, used: 250, sample: sample, now: now)
        return (state, plan)
    }

    func testLaunchArgumentsAndStrictCommandParsing() async throws {
        for args in [[], ["-psn_0_1234"], ["-AppleLanguages", "(en)"], ["-NSFoo", "YES"], ["--check-connection"]] {
            XCTAssertFalse(AgentCLI.isCommand(args))
        }
        XCTAssertTrue(AgentCLI.isCommand(status))
        let args = ["calibrate", UUID().uuidString, "--used", "0.5", "--unit", "GiB"]
        let valid = AgentPacket(arguments: args, token: token)
        guard case .calibrate(let input) = try valid.request() else { return XCTFail() }
        XCTAssertEqual(try input.used(quota: 1_073_741_824), 536_870_912)
        XCTAssertThrowsError(try input.used(quota: 100))
        XCTAssertThrowsError(try AgentPacket(arguments: args, token: nil).request())
        XCTAssertThrowsError(try AgentPacket(version: 2, arguments: args, token: token).request())
        for invalid in [["update"], ["status"], ["status", "--json", "--verbose"], args + ["--remaining", "0"],
                        Array(args.dropLast()), args + ["--token", token], args + ["--confirm-zero", "--confirm-zero"]] {
            XCTAssertTrue(AgentCLI.isCommand(invalid))
            XCTAssertThrowsError(try AgentPacket(arguments: invalid, token: token).request())
        }
    }

    func testZeroRequiresConfirmationForBothInputModes() async throws {
        for (flag, value) in [("--used", "0"), ("--remaining", "1")] {
            let args = ["calibrate", UUID().uuidString, flag, value, "--unit", "GB"]
            guard case .calibrate(let input) = try AgentPacket(arguments: args, token: token).request() else { return XCTFail() }
            XCTAssertThrowsError(try input.used(quota: 1_000_000_000)) {
                XCTAssertEqual($0 as? AgentFailure, .confirmZero)
            }
            guard case .calibrate(let confirmed) = try AgentPacket(arguments: args + ["--confirm-zero"], token: token).request() else {
                return XCTFail()
            }
            XCTAssertEqual(try confirmed.used(quota: 1_000_000_000), 0)
        }
    }

    func testTokenAcceptsCRLFWithoutRelaxingValidation() async throws {
        let args = ["calibrate", UUID().uuidString, "--used", "1", "--unit", "GB"]
        func parse(_ input: String) throws -> String {
            let pipe = Pipe()
            defer { try? pipe.fileHandleForReading.close() }
            try pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try pipe.fileHandleForWriting.close()
            let token = AgentCLI.readToken(from: pipe.fileHandleForReading.fileDescriptor)
            let request = try AgentPacket(arguments: args, token: token).request()
            guard case .calibrate(let value) = request else { throw AgentFailure.invalid }
            return value.token
        }
        let longest = String(repeating: "X", count: 128)
        for ending in ["", "\n", "\r\n"] {
            XCTAssertEqual(try parse(token + ending), token)
            XCTAssertEqual(try parse(longest + ending), longest)
            XCTAssertThrowsError(try parse(longest + "X" + ending))
        }
        for invalid in ["\r\n", "a\rb\n", "a\r\r\n", "a\r", " a\r\n", "a \r\n", "a\t\r\n"] {
            XCTAssertThrowsError(try parse(invalid))
        }
    }

    func testOfflineDoesNotCreateFilesOrReadAnActiveLedger() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertFalse(AgentCLI.run(status, directory: dir).ok)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        let (state, plan) = try fixture()
        var file: StateFile? = try StateFile(directory: dir)
        try file?.save(state)
        XCTAssertFalse(AgentCLI.run(status, directory: dir).ok)
        file = nil
        let snapshot = AgentCLI.run(status, directory: dir)
        XCTAssertEqual(snapshot.source, "disk")
        XCTAssertEqual(snapshot.stale, true)
        XCTAssertEqual(snapshot.plans?.first?.remainingBytes, 750)
        XCTAssertNil(snapshot.plans?.first?.token)
        let args = ["calibrate", plan.id.uuidString, "--used", "1", "--unit", "GB"]
        XCTAssertFalse(AgentCLI.run(args, directory: dir, token: token).ok)
        XCTAssertEqual(try StateFile.readOnly(directory: dir).ledger.accounts[plan.id]?.used, 250)
        try FileManager.default.removeItem(at: dir.appendingPathComponent(".instance"))
        XCTAssertThrowsError(try StateFile.readOnly(directory: dir))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".instance").path))
    }

    func testPublicProjectionHidesInternalStateAndExpiredReadings() async throws {
        var (state, plan) = try fixture()
        let end = Cycle(plan: plan, at: Date()).end
        state.options.cliWrite = false
        let result = AgentResponse.status(state, now: end, tokens: [plan.id:token], stale: false)
        XCTAssertNil(result.plans?.first?.token)
        XCTAssertNil(result.plans?.first?.remainingBytes)
        XCTAssertTrue(result.plans?.first?.uncertain == true)
        let data = try result.json()
        let output = String(decoding: data, as: UTF8.self)
        for hidden in [token, "sensitive-prefix", "baseline", "nodeIDs", "groupIDs", "cliWrite"] {
            XCTAssertFalse(output.contains(hidden))
        }
    }

    func testLiveSocketUsesInMemoryStateAndRejectsWritesAfterStop() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        defer { withExtendedLifetime(file) {} }
        let (state, plan) = try fixture()
        try file.save(AppState())
        let server = try AgentServer(directory: dir) { [token] request in
            switch request {
            case .status:
                return .status(state, now: Date(), tokens: [plan.id:token], stale: false)
            case .calibrate(let input):
                return input.token == token && input.id == plan.id ? .saved : .error(.stale)
            }
        }
        let result = await Task.detached { [status] in AgentCLI.run(status, directory: dir) }.value
        XCTAssertEqual(result.source, "live")
        XCTAssertEqual(result.plans?.first?.usedBytes, 250)
        XCTAssertEqual(result.plans?.first?.token, token)
        let args = ["calibrate", plan.id.uuidString, "--used", "0.0000001", "--unit", "GB"]
        let sent = await Task.detached { [token] in AgentCLI.run(args, directory: dir, token: token) }.value
        XCTAssertTrue(sent.ok)
        server.stop()
        XCTAssertFalse(AgentCLI.run(status, directory: dir).ok)
        XCTAssertFalse(AgentCLI.run(args, directory: dir, token: token).ok)
    }

    func testUnsafeEndpointsAndLongPathsCannotReplaceFiles() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let long = dir.appendingPathComponent(String(repeating: "长", count: 32))
        let file = try StateFile(directory: long)
        defer { withExtendedLifetime(file) {} }
        XCTAssertThrowsError(try AgentServer(directory: long) { _ in .saved })
        let path = long.appendingPathComponent("c.sock")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        let other = try StateFile(directory: dir)
        defer { withExtendedLifetime(other) {} }
        let unsafe = dir.appendingPathComponent("c.sock")
        try Data([42]).write(to: unsafe)
        XCTAssertThrowsError(try AgentServer(directory: dir) { _ in .saved })
        XCTAssertEqual(try Data(contentsOf: unsafe), Data([42]))
    }

    func testShutdownLeavesReplacementAndSharedDirectoryUntouched() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        defer { withExtendedLifetime(file) {} }
        let server = try AgentServer(directory: dir) { _ in .saved }
        let path = AgentSocket.path(dir)
        XCTAssertEqual(unlink(path), 0)
        try Data([42]).write(to: URL(fileURLWithPath: path))
        server.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        XCTAssertThrowsError(try AgentServer(directory: dir) { _ in .saved })
        XCTAssertThrowsError(try StateFile.readOnly(directory: dir))
    }

    func testMalformedAndOversizedFramesNeverReachHandler() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        defer { withExtendedLifetime(file) {} }
        let server = try AgentServer(directory: dir) { _ in XCTFail("unexpected request"); return .saved }
        defer { server.stop() }
        let unsupported = AgentPacket(version: 2, arguments: status, token: nil)
        for frame in [Data([123]), Data(repeating: 65, count: AgentSocket.requestLimit + 1), try JSONEncoder().encode(unsupported)] {
            let failure = try await Task.detached {
                let fd = try AgentSocket.connect(dir)
                defer { close(fd) }
                try AgentSocket.send(frame, fd: fd, limit: 4096)
                let data = try AgentSocket.receive(fd, limit: 4096, seconds: 3)
                return try JSONDecoder().decode(AgentResponse.self, from: data).error
            }.value
            XCTAssertEqual(failure, .invalid)
        }
    }

    func testLostReplyNeverReportsSavedOrFallsBackToDisk() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        defer { withExtendedLifetime(file) {} }
        try file.save(AppState())
        let listener = try AgentSocket.open(dir, listening: true)
        defer { close(listener) }
        let write = ["calibrate", UUID().uuidString, "--used", "0.5", "--unit", "GB"]
        for command in [status, write] {
            let client = Task.detached { [token] in
                AgentCLI.run(command, directory: dir, token: command == write ? token : nil)
            }
            try AgentSocket.wait(listener, for: POLLIN, until: .now + .seconds(3))
            let peer = try AgentSocket.accept(listener)
            _ = try AgentSocket.receive(peer, limit: AgentSocket.requestLimit, seconds: 3)
            close(peer)
            let response = await client.value
            XCTAssertEqual(response.error, command == write ? .outcomeUnknown : .unavailable)
            XCTAssertNil(response.plans)
        }
    }
}
