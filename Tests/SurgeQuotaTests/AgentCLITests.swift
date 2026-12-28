import Foundation
import XCTest
import QuotaCore
@testable import QuotaSurge
@testable import SurgeQuota

@MainActor
final class AgentCLITests: XCTestCase {
    private let status = ["status", "--json"]
    private let redacted = ["status", "--redacted", "--json"]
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

    func testRedactedStatusAllowlistAndOfflineProjection() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertThrowsError(try AgentPacket(arguments: redacted, token: token).request())
        for invalid in [["status", "--json", "--redacted"], ["status", "--redacted"], redacted + ["--verbose"]] {
            XCTAssertEqual(AgentCLI.run(invalid, directory: dir).error, .invalid)
        }
        XCTAssertEqual(AgentCLI.run(redacted, directory: dir).error, .unavailable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        var (state, _) = try fixture()
        var other = Plan()
        other.name = "Private"
        other.prefixes = ["Hidden"]
        other.quota = 2048
        other.unit = .gb
        let now = Date()
        try state.ledger.save(other, used: nil, sample: Sample(date: now, nodes: [], counters: [:]), now: now)
        var file: StateFile? = try StateFile(directory: dir)
        try file?.save(state)
        XCTAssertEqual(AgentCLI.run(redacted, directory: dir).error, .unavailable)
        file = nil

        let result = AgentCLI.run(redacted, directory: dir)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.source, "disk")
        XCTAssertEqual(result.stale, true)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: result.json()) as? [String:Any])
        XCTAssertEqual(Set(json.keys), ["version", "ok", "source", "stale", "summaries"])
        let rows = try XCTUnwrap(json["summaries"] as? [[String:Any]])
        guard rows.count == 2 else { return XCTFail("Expected both plans") }
        XCTAssertEqual(Set(rows[0].keys), ["index", "unit", "quotaBytes", "usedBytes", "remainingBytes", "uncertain"])
        XCTAssertEqual(rows[0]["index"] as? Int, 1)
        XCTAssertEqual(rows[0]["unit"] as? String, "GiB")
        XCTAssertEqual(rows[0]["quotaBytes"] as? Int, 1000)
        XCTAssertEqual(rows[0]["usedBytes"] as? Int, 250)
        XCTAssertEqual(rows[0]["remainingBytes"] as? Int, 750)
        XCTAssertEqual(Set(rows[1].keys), ["index", "unit", "quotaBytes", "uncertain"])
        XCTAssertEqual(rows[1]["index"] as? Int, 2)
        XCTAssertEqual(rows[1]["unit"] as? String, "GB")
        XCTAssertEqual(rows[1]["uncertain"] as? Bool, true)
    }

    func testRedactedZeroUnmatchedAndMissedReset() async throws {
        var (state, plan) = try fixture()
        let now = Date()
        try state.ledger.save(plan, used: 0, sample: Sample(date: now, nodes: [], counters: [:]), now: now)
        let zero = AgentResponse.redacted(state, now: now, stale: false).summaries?.first
        XCTAssertEqual(zero?.usedBytes, 0)
        XCTAssertEqual(zero?.remainingBytes, plan.quota)
        XCTAssertEqual(zero?.uncertain, false)
        let unmatched = AgentResponse.redacted(state, now: now, stale: false, unreliable: [plan.id])
        XCTAssertEqual(unmatched.summaries?.first?.uncertain, true)
        let end = Cycle(plan: plan, at: now).end
        let missed = AgentResponse.redacted(state, now: end, stale: false).summaries?.first
        XCTAssertNil(missed?.usedBytes)
        XCTAssertNil(missed?.remainingBytes)
        XCTAssertEqual(missed?.uncertain, true)
    }

    func testRedactedQueryRejectsFullOrUnexpectedResponses() async throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        defer { withExtendedLifetime(file) {} }
        let (state, plan) = try fixture()
        let server = try AgentServer(directory: dir) { [token] _ in
            .status(state, now: Date(), tokens: [plan.id: token], stale: false)
        }
        defer { server.stop() }
        let result = await Task.detached { [redacted] in AgentCLI.run(redacted, directory: dir) }.value
        XCTAssertEqual(result.error, .unavailable)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: result.json()) as? [String:Any])
        XCTAssertEqual(Set(json.keys), ["version", "ok", "error"])
    }

    func testDiscoverOnlyReadsLocalGroupsAndProjectsAnonymousRows() async throws {
        let dir = directory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cli = dir.appendingPathComponent("stub")
        let client = SurgeClient(executable: cli) { _ in XCTFail("Unexpected fetch"); throw SurgeError.offline }
        let missing = await AgentCLI.discover(client)
        XCTAssertEqual(missing.error, .unavailable)
        try """
        #!/bin/sh
        case "$*" in
        'profile section get Proxy Group')
          echo 'Blue = select, policy-path=https://hidden.invalid/list?token=secret'
          echo 'Copy = select, policy-path=https://hidden.invalid/list?token=secret'
          echo 'Mix = select, Blue, Other'
          echo 'Other = select, policy-path=local.list' ;;
        '--raw dump policy-group-sub-policies')
          echo '{"map":{"Blue":[{"name":"First","isGroup":false}],"Copy":[{"name":"Second","isGroup":false}]}}' ;;
        *) exit 1 ;;
        esac
        """.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let result = await AgentCLI.discover(client)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: result.json()) as? [String:Any])
        XCTAssertEqual(Set(json.keys), ["version", "ok", "sources"])
        let rows = try XCTUnwrap(json["sources"] as? [[String:Any]])
        XCTAssertEqual(rows.count, 2)
        for (offset, row) in rows.enumerated() {
            XCTAssertEqual(Set(row.keys), ["index", "matchedNodes", "canFetch"])
            XCTAssertEqual(row["index"] as? Int, offset + 1)
            XCTAssertEqual(row["matchedNodes"] as? Int, offset == 0 ? 2 : 0)
            XCTAssertEqual(row["canFetch"] as? Bool, offset == 0)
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
            case .redacted:
                return .error(.invalid)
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
        for command in [status, redacted, write] {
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
            XCTAssertNil(response.summaries)
        }
    }
}

extension AgentCLITests {
    func testDiagnosticAllowlist() throws {
        let failure = AgentResponse.discoveryFailure(SurgeError.old("private"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: failure.json()) as? [String:Any])
        XCTAssertEqual(Set(json.keys), ["version", "ok", "error", "reason", "requiredVersion"])
        XCTAssertEqual(json["requiredVersion"] as? String, "6.11.0")
        XCTAssertEqual(json["reason"] as? String, "surgeVersionTooOld")
        XCTAssertFalse(String(decoding: try failure.json(), as: UTF8.self).contains("private"))
    }
}

extension AgentCLITests {
    func testDiscoveryRecoversFromUntrustedFailureToEmptySuccess() async throws {
        let dir = directory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cli = dir.appendingPathComponent("fake")
        func install(_ code: String) throws {
            try ("#!/bin/sh\n" + code).write(to: cli, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        }
        try install("echo 'connection refused https://private.invalid/secret'; exit 2")
        let client = SurgeClient(executable: cli)
        let failure = await AgentCLI.discover(client)
        XCTAssertEqual(failure.reason, "connectionFailed")
        XCTAssertNil(failure.requiredVersion)
        XCTAssertNil(failure.sources)
        XCTAssertFalse(String(decoding: try failure.json(), as: UTF8.self).contains("private"))
        try install("case \"$*\" in 'profile section get Proxy Group') exit 0 ;; *) echo '{\"map\":{}}' ;; esac")
        let empty = await AgentCLI.discover(client)
        XCTAssertTrue(empty.ok)
        XCTAssertEqual(empty.sources?.count, 0)
        XCTAssertNil(empty.reason)
    }
}
