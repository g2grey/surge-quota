import Darwin
import Foundation

public struct AppState: Codable, Sendable {
    // A fixed interval can temporarily have exactly the same bounds as a
    // calendar month. Older clients must refuse it rather than guess next month.
    public var version: Int { ledger.plans.contains { $0.fixedReset != nil } ? 2 : 1 }
    public var ledger = Ledger()
    public var options = Options()
    public init() {}

    private enum CodingKeys: String, CodingKey { case version, ledger, options }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        ledger = try fields.decode(Ledger.self, forKey: .ledger)
        options = try fields.decode(Options.self, forKey: .options)
        guard try fields.decode(Int.self, forKey: .version) == version else { throw StorageError.invalid }
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(version, forKey: .version)
        try fields.encode(ledger, forKey: .ledger)
        try fields.encode(options, forKey: .options)
    }

    public func validate() throws {
        guard (1...100).contains(options.reminders.lowPercent),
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

    public convenience init(directory: URL) throws {
        try self.init(directory: directory, reading: false)
    }

    /// No mkdir, lock-file creation, or fallback to a stale snapshot while the app owns the ledger.
    public static func readOnly(directory: URL) throws -> AppState {
        let file = try StateFile(directory: directory, reading: true)
        let state = try file.load()
        guard probe(file.lock) else { throw StorageError.locked }
        return state
    }

    // Release immediately both before and after decoding so a slow read never holds up launch.
    private static func probe(_ descriptor: Int32) -> Bool {
        flock(descriptor, LOCK_SH | LOCK_NB) == 0 && flock(descriptor, LOCK_UN) == 0
    }

    // A CLI probe can briefly hold a shared lock. Give it time to finish, but
    // never proceed without exclusive ownership or wait indefinitely on another GUI.
    static func claimOwner(_ descriptor: Int32, wait: () -> Void = { usleep(5_000) }) -> Bool {
        var retries = 5
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, retries > 0 else { return false }
            retries -= 1
            wait()
        }
        return true
    }

    private init(directory: URL, reading: Bool) throws {
        if !reading {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw StorageError.unsafe }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            close(dir)
            throw StorageError.unsafe
        }
        let flags = reading ? O_RDONLY : O_RDWR | O_CREAT
        let lockFD = openat(dir, ".instance", flags | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard lockFD >= 0, fstat(lockFD, &info) == 0, info.st_uid == geteuid(),
              info.st_nlink == 1, info.st_mode & S_IFMT == S_IFREG else {
            if lockFD >= 0 { close(lockFD) }
            close(dir)
            throw StorageError.unsafe
        }
        guard reading ? Self.probe(lockFD) : Self.claimOwner(lockFD) else {
            close(lockFD)
            close(dir)
            throw StorageError.locked
        }
        fd = dir
        lock = lockFD
    }

    private let lock: Int32
    deinit { close(lock); close(fd) }

    private func checkFile(_ filename: String) throws -> Bool {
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
        guard let state = try read(AppState.self, from: filename) else { return AppState() }
        try state.validate()
        return state
    }

    func read<T: Decodable>(_ type: T.Type, from filename: String) throws -> T? {
        guard try checkFile(filename) else { return nil }
        let input = openat(fd, filename, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard input >= 0 else { throw StorageError.unsafe }
        let stream = FileHandle(fileDescriptor: input, closeOnDealloc: true)
        defer { try? stream.close() }
        var info = stat()
        guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1,
              filename == self.filename || info.st_mode & 0o777 == 0o600 else { throw StorageError.unsafe }
        do {
            guard let data = try stream.read(upToCount: maxSize + 1), data.count <= maxSize else {
                throw StorageError.invalid
            }
            return try JSONDecoder().decode(type, from: data)
        } catch { throw StorageError.invalid }
    }

    public func save(_ state: AppState) throws {
        try state.validate()
        try write(state, to: filename)
    }

    func write<T: Encodable>(_ state: T, to filename: String) throws {
        let data = try JSONEncoder().encode(state)
        guard data.count <= maxSize else { throw StorageError.writeFailed }
        _ = try checkFile(filename)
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
