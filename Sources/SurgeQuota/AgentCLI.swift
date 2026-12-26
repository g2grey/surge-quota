import Darwin
import Foundation
import QuotaCore

enum AgentFailure: String, Error, Codable {
    case invalid, unavailable, busy, writeDisabled, stale, failed, notFound, confirmZero, outcomeUnknown
}

enum AgentRequest: Sendable {
    case status
    case calibrate(AgentCalibration)
}

struct AgentCalibration: Sendable {
    let id: UUID
    let token: String
    let bytes: Int64
    let remaining: Bool
    let confirmZero: Bool

    func used(quota: Int64) throws -> Int64 {
        guard quota > 0, (0...quota).contains(bytes) else { throw AgentFailure.invalid }
        let value = remaining ? quota - bytes : bytes
        guard value > 0 || confirmZero else { throw AgentFailure.confirmZero }
        return value
    }
}

/// The server applies exactly the same allowlist as the command-line client.
struct AgentPacket: Codable, Sendable {
    var version = 1
    let arguments: [String]
    let token: String?

    func request() throws -> AgentRequest {
        guard version == 1 else { throw AgentFailure.invalid }
        if arguments == ["status", "--json"], token == nil { return .status }
        let a = arguments
        guard a.count == 6 || (a.count == 7 && a[6] == "--confirm-zero"),
              a[0] == "calibrate", let id = UUID(uuidString: a[1]),
              a[2] == "--used" || a[2] == "--remaining", a[4] == "--unit",
              let unit = VolumeUnit(rawValue: a[5]), let bytes = Amount.bytes(a[3], factor: unit.bytes),
              let token, (1...128).contains(token.utf8.count), token.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw AgentFailure.invalid }
        return .calibrate(AgentCalibration(id: id, token: token, bytes: bytes,
                                           remaining: a[2] == "--remaining", confirmZero: a.count == 7))
    }
}

/// Only expose this projection. Neither the ledger nor underlying CLI errors cross the socket.
struct AgentResponse: Codable, Sendable {
    struct Reading: Codable, Sendable {
        let id: UUID
        let name: String
        let unit: VolumeUnit
        let quotaBytes: Int64
        let usedBytes: Int64?
        let remainingBytes: Int64?
        let sampledAt: Date?
        let resetAt: Date
        let uncertain: Bool
        let reason: UncertaintyReason?
        let token: String?
    }

    var version = 1
    let ok: Bool
    var error: AgentFailure?
    var source: String?
    var stale: Bool?
    var plans: [Reading]?

    static let saved = Self(ok: true)
    static func error(_ code: AgentFailure) -> Self { Self(ok: false, error: code) }

    static func status(
        _ state: AppState, now: Date, tokens: [UUID:String], stale: Bool,
        conflicts: Set<UUID> = [], disk: Bool = false
    ) -> Self {
        let plans = state.ledger.plans.map { plan in
            let meter = Meter(plan: plan, state: state, now: now, conflict: conflicts.contains(plan.id))
            return Reading(id: plan.id, name: plan.name, unit: plan.unit, quotaBytes: plan.quota,
                           usedBytes: meter.used, remainingBytes: meter.used.map { plan.quota - $0 },
                           sampledAt: meter.sampled, resetAt: meter.end, uncertain: meter.uncertain,
                           reason: meter.reason, token: !disk && state.options.cliWrite ? tokens[plan.id] : nil)
        }
        return Self(ok: true, source: disk ? "disk" : "live", stale: disk || stale, plans: plans)
    }

    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}

enum AgentCLI {
    static func isCommand(_ arguments: [String]) -> Bool {
        guard let first = arguments.first, arguments != ["--check-connection"] else { return false }
        return !["-psn_", "-Apple", "-NS"].contains { first.hasPrefix($0) }
    }

    static func main(_ arguments: [String]) -> Never {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("Surge Quota", isDirectory: true)
        let result = directory.map {
            run(arguments, directory: $0, token: arguments.first == "calibrate" ? readToken() : nil)
        } ?? .error(.unavailable)
        guard let data = try? result.json() else { exit(1) }
        print(String(decoding: data, as: UTF8.self))
        exit(result.ok ? 0 : 1)
    }

    // One short line on stdin. Never put the operation token in process arguments.
    static func readToken(from input: Int32 = STDIN_FILENO) -> String? {
        guard isatty(input) == 0 else { return nil }
        let deadline = ContinuousClock.now + .seconds(2)
        var bytes = [UInt8]()
        var pendingCR = false
        while bytes.count <= 128 {
            var byte: UInt8 = 0
            do { try AgentSocket.wait(input, for: POLLIN, until: deadline) }
            catch { return nil }
            let count = read(input, &byte, 1)
            guard count >= 0, !pendingCR || byte == 10 else { return nil }
            if count == 0 || byte == 10 { return String(bytes: bytes, encoding: .ascii) }
            if byte == 13 { pendingCR = true } else { bytes.append(byte) }
        }
        return nil
    }

    static func run(_ arguments: [String], directory: URL, token: String? = nil) -> AgentResponse {
        let packet = AgentPacket(arguments: arguments, token: token)
        guard let request = try? packet.request() else { return .error(.invalid) }
        let fd: Int32
        do { fd = try AgentSocket.connect(directory) }
        catch {
            guard case .status = request, let state = try? StateFile.readOnly(directory: directory)
            else { return .error(.unavailable) }
            return .status(state, now: Date(), tokens: [:], stale: true, disk: true)
        }
        defer { close(fd) }
        do {
            try AgentSocket.send(try JSONEncoder().encode(packet), fd: fd, limit: AgentSocket.requestLimit)
            let timeout = arguments.first == "status" ? 5 : 30
            let data = try AgentSocket.receive(fd, limit: AgentSocket.responseLimit, seconds: timeout)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let response = try decoder.decode(AgentResponse.self, from: data)
            guard response.version == 1 else { throw AgentFailure.invalid }
            return response
        } catch {
            // A disconnected client cannot infer whether the owner committed a write.
            if case .calibrate = request { return .error(.outcomeUnknown) }
            return .error(.unavailable)
        }
    }
}
