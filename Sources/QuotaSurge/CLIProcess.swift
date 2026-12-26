import AppKit
import Darwin
import Foundation

public enum SurgeError: Error, Equatable, Sendable {
    case unavailable, offline, incompatible, timeout
}

/// Read-only commands only. Raw output and parsing diagnostics never escape this module.
struct CLIProcess: Sendable {
    let executable: URL?
    let timeout: TimeInterval
    private static let bundleID = "com.nssurge.surge-mac"

    @MainActor private static func installedCLI() throws -> URL {
        let candidates = [
            URL(fileURLWithPath: "/Applications/Surge.app"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Surge.app"),
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        ]
        for case let location? in candidates {
            let app = location.resolvingSymlinksInPath()
            let tool = app.appendingPathComponent("Contents/Applications/surge-cli")
            guard Bundle(url: app)?.bundleIdentifier == bundleID,
                  tool.resolvingSymlinksInPath().path == tool.path,
                  FileManager.default.isExecutableFile(atPath: tool.path) else { continue }
            return tool
        }
        throw SurgeError.unavailable
    }

    func dump(_ args: [String]) async throws -> Data {
        try await read(args, frame: nil)
    }

    func watch(_ frame: @escaping @Sendable (Data) throws -> Void) async throws {
        _ = try await read(["--raw", "watch", "traffic"], frame: frame)
    }

    private func read(_ args: [String], frame: (@Sendable (Data) throws -> Void)?) async throws -> Data {
        let url: URL
        if let executable { url = executable } else { url = try await Self.installedCLI() }
        let cancellation = Cancellation()
        // Pipe polling and child reaping must not block the main thread or the cooperative executor.
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try run(url, args, cancellation, frame: frame)
                    })
                }
            }
        } onCancel: { cancellation.request() }
    }

    private func run(
        _ url: URL, _ args: [String], _ cancellation: Cancellation,
        frame: (@Sendable (Data) throws -> Void)?
    ) throws -> Data {
        try cancellation.check()
        let process = Process()
        let output = Pipe()
        process.executableURL = url
        process.arguments = args
        // Discard stderr at the source: no back pressure and no sensitive diagnostic capture.
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = output
        process.environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL"].contains($0.key)
        }.merging(["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]) { _, new in new }
        do { try process.run() } catch { throw SurgeError.unavailable }
        defer {
            try? output.fileHandleForReading.close()
            if process.isRunning {
                process.terminate()
                for _ in 0..<20 where process.isRunning { usleep(10_000) }
                if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
            }
            process.waitUntilExit()
        }

        let clock = ContinuousClock()
        var deadline = clock.now.advanced(by: .seconds(timeout))
        let stdout = output.fileHandleForReading.fileDescriptor
        var fds = [
            pollfd(fd: stdout, events: Int16(POLLIN), revents: 0),
            pollfd(fd: cancellation.signal, events: Int16(POLLIN), revents: 0)
        ]
        var chunk = [UInt8](repeating: 0, count: 32_768)
        var buffer = Data()
        let frameLimit = 2 * 1_024 * 1_024
        let dumpLimit = 16 * 1_024 * 1_024
        while true {
            try cancellation.check()
            let remaining = clock.now.duration(to: deadline)
            guard remaining > .zero else { throw SurgeError.timeout }
            let milliseconds = min(Double(Int32.max), ceil(remaining / .milliseconds(1)))
            let ready = poll(&fds, 2, Int32(milliseconds))
            if ready == 0 { continue }
            if ready < 0 && errno == EINTR { continue }
            try cancellation.check()
            guard ready > 0, fds[1].revents == 0, fds[0].revents & Int16(POLLNVAL | POLLERR) == 0
            else { throw SurgeError.offline }
            let bytes = chunk.withUnsafeMutableBytes { Darwin.read(stdout, $0.baseAddress, $0.count) }
            if bytes < 0 && errno == EINTR { continue }
            guard bytes >= 0 else { throw SurgeError.offline }
            if bytes == 0 { break }
            buffer.append(contentsOf: chunk.prefix(bytes))
            if let frame {
                while let newline = buffer.firstIndex(of: 10) {
                    let line = buffer[..<newline]
                    guard line.count <= frameLimit else { throw SurgeError.incompatible }
                    if !line.isEmpty {
                        try cancellation.check()
                        // The watch task can live for weeks on one utility thread.
                        try autoreleasepool { try frame(Data(line)) }
                        deadline = clock.now.advanced(by: .seconds(60))
                    }
                    buffer.removeSubrange(...newline)
                }
                guard buffer.count <= frameLimit else { throw SurgeError.incompatible }
            } else if buffer.count > dumpLimit {
                throw SurgeError.incompatible
            }
        }
        // A child can close stdout but keep running. Bound that wait as well.
        let exitDeadline = min(deadline, clock.now.advanced(by: .seconds(1)))
        while process.isRunning {
            try cancellation.check()
            guard clock.now < exitDeadline else { throw SurgeError.timeout }
            usleep(10_000)
        }
        try cancellation.check()
        guard process.terminationStatus == 0 else { throw SurgeError.offline }
        if let frame, !buffer.isEmpty { try frame(buffer) }
        return buffer
    }
}

/// One lock-protected cancellation flag per invocation, including cancellation before launch.
private final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    // Closing the only write end wakes poll even if stdout stays silent. The
    // read end stays alive until the worker has stopped polling and reaped its child.
    private let wake = Pipe()
    var signal: Int32 { wake.fileHandleForReading.fileDescriptor }
    func request() {
        lock.withLock {
            guard !cancelled else { return }
            cancelled = true
            try? wake.fileHandleForWriting.close()
        }
    }
    func check() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }
}
