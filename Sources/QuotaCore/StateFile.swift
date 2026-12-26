import Darwin
import Foundation

public struct AppState: Codable, Sendable {
    public var version = 1
    public var ledger = Ledger()
    public var options = Options()
    public init() {}

    public func validate() throws {
        guard version == 1, (1...100).contains(options.reminders.lowPercent),
              (1...100).contains(options.reminders.fastPercent) else { throw StorageError.invalid }
        try ledger.validate()
    }
}

public enum StorageError: Error, Sendable {
    case locked, unsafe, invalid, writeFailed
}

/// The directory descriptor anchors all operations. Only a single owner can publish snapshots.
public final class StateFile: Sendable {
    private let fd: Int32
    private let filename = "state.json"
    private let maxSize = 32 * 1024 * 1024

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw StorageError.unsafe }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            close(dir)
            throw StorageError.unsafe
        }
        let lockFD = openat(dir, ".instance", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lockFD >= 0, fstat(lockFD, &info) == 0, info.st_uid == geteuid(),
              info.st_nlink == 1, info.st_mode & S_IFMT == S_IFREG else {
            if lockFD >= 0 { close(lockFD) }
            close(dir)
            throw StorageError.unsafe
        }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            close(lockFD)
            close(dir)
            throw StorageError.locked
        }
        fd = dir
        lock = lockFD
    }

    private let lock: Int32
    deinit { close(lock); close(fd) }

    private func checkFile() throws -> Bool {
        var info = stat()
        if fstatat(fd, filename, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return false }
            throw StorageError.unsafe
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_size <= maxSize else { throw StorageError.unsafe }
        return true
    }

    public func load() throws -> AppState {
        guard try checkFile() else { return AppState() }
        let input = openat(fd, filename, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard input >= 0 else { throw StorageError.unsafe }
        let stream = FileHandle(fileDescriptor: input, closeOnDealloc: true)
        defer { try? stream.close() }
        do {
            guard let data = try stream.read(upToCount: maxSize + 1), data.count <= maxSize else {
                throw StorageError.invalid
            }
            let state = try JSONDecoder().decode(AppState.self, from: data)
            try state.validate()
            return state
        } catch { throw StorageError.invalid }
    }

    public func save(_ state: AppState) throws {
        try state.validate()
        let data = try JSONEncoder().encode(state)
        guard data.count <= maxSize else { throw StorageError.writeFailed }
        _ = try checkFile()
        let temp = ".out-\(UUID().uuidString)"
        let output = openat(fd, temp, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_EXCL, 0o600)
        guard output >= 0 else { throw StorageError.writeFailed }
        let stream = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        do {
            try stream.write(contentsOf: data)
            try stream.synchronize()
            try stream.close()
            guard renameat(fd, temp, fd, filename) == 0 else { throw StorageError.writeFailed }
        } catch {
            try? stream.close()
            unlinkat(fd, temp, 0)
            throw StorageError.writeFailed
        }
    }
}
