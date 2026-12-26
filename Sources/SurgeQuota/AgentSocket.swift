import Darwin
import Foundation
import os

/// One request and one response per connection, each framed by a half-close.
/// A peer cannot extend the absolute deadline by dribbling in individual bytes.
enum AgentSocket {
    static let requestLimit = 1024
    static let responseLimit = 1_048_576
    static func path(_ directory: URL) -> String { directory.appendingPathComponent("c.sock").path }

    private static func prepare(_ fd: Int32) throws {
        var on: Int32 = 1
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on))) == 0
        else { throw AgentFailure.unavailable }
    }

    private static func verifyPeer(_ fd: Int32) throws {
        var uid = uid_t(), gid = gid_t()
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { throw AgentFailure.unavailable }
    }

    static func connect(_ directory: URL) throws -> Int32 {
        try open(directory, listening: false)
    }

    static func open(_ directory: URL, listening: Bool) throws -> Int32 {
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw AgentFailure.unavailable }
        let socketPath = path(directory)
        let bytes = Array(socketPath.utf8) + [0]
        var address = sockaddr_un()
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw AgentFailure.unavailable }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        // Only the instance-lock owner gets to remove a crashed listener's socket.
        if listening, lstat(socketPath, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid(), unlink(socketPath) == 0
            else { throw AgentFailure.unavailable }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw AgentFailure.unavailable }
        do {
            try prepare(fd)
            let size = socklen_t(address.sun_len)
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    listening ? Darwin.bind(fd, $0, size) : Darwin.connect(fd, $0, size)
                }
            }
            guard result == 0 else { throw AgentFailure.unavailable }
            if listening {
                guard listen(fd, 8) == 0 else {
                    unlink(socketPath)
                    throw AgentFailure.unavailable
                }
            } else { try verifyPeer(fd) }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    static func accept(_ listener: Int32) throws -> Int32 {
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else { throw AgentFailure.unavailable }
        do {
            try prepare(fd)
            try verifyPeer(fd)
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    static func wait(_ fd: Int32, for event: Int32, until deadline: ContinuousClock.Instant) throws {
        var descriptor = pollfd(fd: fd, events: Int16(event), revents: 0)
        while true {
            let time = ContinuousClock.now.duration(to: deadline).components
            let ms = time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000
            guard ms > 0 else { throw AgentFailure.unavailable }
            let ready = poll(&descriptor, 1, Int32(ms))
            if ready < 0, errno == EINTR { continue }
            guard ready > 0, descriptor.revents & Int16(POLLERR | POLLNVAL) == 0 else {
                throw AgentFailure.unavailable
            }
            return
        }
    }

    static func send(_ data: Data, fd: Int32, limit: Int) throws {
        guard !data.isEmpty, data.count <= limit else { throw AgentFailure.invalid }
        let deadline = ContinuousClock.now + .seconds(2)
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                try wait(fd, for: POLLOUT, until: deadline)
                let n = Darwin.send(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, 0)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw AgentFailure.unavailable }
                offset += n
            }
        }
        guard shutdown(fd, SHUT_WR) == 0 else { throw AgentFailure.unavailable }
    }

    static func receive(_ fd: Int32, limit: Int, seconds: Int) throws -> Data {
        let deadline = ContinuousClock.now + .seconds(seconds)
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: min(8192, limit + 1))
        while true {
            try wait(fd, for: POLLIN, until: deadline)
            let n = chunk.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n >= 0, data.count + n <= limit else { throw AgentFailure.invalid }
            if n == 0 { return data }
            data.append(contentsOf: chunk.prefix(n))
        }
    }
}

/// Retained by the GUI while it owns StateFile. Socket IO never occupies the main actor.
final class AgentServer {
    private let listener: DispatchSourceRead
    private let path: String
    private let inode: ino_t
    private let stopped = OSAllocatedUnfairLock(initialState: false)

    init(directory: URL, handler: @escaping @MainActor @Sendable (AgentRequest) async -> AgentResponse) throws {
        let fd = try AgentSocket.open(directory, listening: true)
        path = AgentSocket.path(directory)
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else {
            close(fd)
            throw AgentFailure.unavailable
        }
        inode = info.st_ino
        let workers = DispatchQueue.global(qos: .utility)
        let slots = DispatchSemaphore(value: 8)
        listener = DispatchSource.makeReadSource(fileDescriptor: fd, queue: workers)
        listener.setCancelHandler { close(fd) }
        listener.setEventHandler { [stopped] in
            guard let client = try? AgentSocket.accept(fd) else { return }
            guard slots.wait(timeout: .now()) == .success else { close(client); return }
            @Sendable func reply(_ response: AgentResponse) {
                defer { close(client); slots.signal() }
                try? AgentSocket.send(response.json(), fd: client, limit: AgentSocket.responseLimit)
            }
            workers.async {
                do {
                    let data = try AgentSocket.receive(client, limit: AgentSocket.requestLimit, seconds: 2)
                    let request = try JSONDecoder().decode(AgentPacket.self, from: data).request()
                    Task { @MainActor in
                        let response: AgentResponse = stopped.withLock { $0 } ? .error(.busy) : await handler(request)
                        workers.async { reply(response) }
                    }
                } catch { reply(.error(.invalid)) }
            }
        }
        listener.resume()
    }

    func stop() {
        guard stopped.withLock({ value in defer { value = true }; return !value }) else { return }
        listener.cancel()
        var info = stat()
        if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, info.st_ino == inode {
            unlink(path)
        }
    }

    deinit { stop() }
}
