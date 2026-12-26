import Darwin
import Foundation
import QuotaCore

/// The app already holds the instance lock. Keep this small file separate from ledger edits.
actor UpdateStore {
    struct Record: Codable, Equatable, Sendable {
        var lastAttemptAt: Date?
        var rateLimitUntil: Date?
        var ignoredVersion: String?
        var latestVersion: String?

        func validate() throws {
            // Every published file begins with an attempt. An unrelated JSON object is not a fresh install.
            guard lastAttemptAt != nil else { throw StorageError.invalid }
            for value in [ignoredVersion, latestVersion].compactMap({ $0 }) {
                guard UpdateVersion(value) != nil else { throw StorageError.invalid }
            }
            for value in [lastAttemptAt, rateLimitUntil].compactMap({ $0 }) {
                guard (Date.distantPast...Date.distantFuture).contains(value) else { throw StorageError.invalid }
            }
        }
    }

    private let directory: URL
    private let filename = "update-check.json"
    private let maxSize = 4096

    init(directory: URL) { self.directory = directory }

    private func openDirectory() throws -> Int32 {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw StorageError.unsafe }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            close(fd)
            throw StorageError.unsafe
        }
        return fd
    }

    private func validate(_ info: stat) throws {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & 0o777 == 0o600, info.st_size <= maxSize else { throw StorageError.unsafe }
    }

    func load() throws -> Record {
        let fd = try openDirectory()
        defer { close(fd) }
        return try read(from: fd)
    }

    private func read(from fd: Int32) throws -> Record {
        let input = openat(fd, filename, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard input >= 0 else {
            if errno == ENOENT { return Record() }
            throw StorageError.unsafe
        }
        let file = FileHandle(fileDescriptor: input, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(input, &info) == 0 else { throw StorageError.unsafe }
        try validate(info)
        guard let data = try file.read(upToCount: maxSize + 1), data.count <= maxSize else {
            throw StorageError.invalid
        }
        let record = try JSONDecoder().decode(Record.self, from: data)
        try record.validate()
        return record
    }

    func save(_ record: Record) throws {
        try record.validate()
        let data = try JSONEncoder().encode(record)
        guard data.count <= maxSize else { throw StorageError.invalid }
        let fd = try openDirectory()
        defer { close(fd) }
        // Check again before each write, including manual checks in a long-running process.
        _ = try read(from: fd)
        let tmp = ".update-\(UUID().uuidString)"
        let output = openat(fd, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw StorageError.writeFailed }
        let file = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            try file.synchronize()
            try file.close()
            guard renameat(fd, tmp, fd, filename) == 0 else { throw StorageError.writeFailed }
        } catch {
            try? file.close()
            unlinkat(fd, tmp, 0)
            throw StorageError.writeFailed
        }
    }

    func clearLatest() throws {
        var record = try load()
        if record.latestVersion != nil {
            record.latestVersion = nil
            try save(record)
        }
    }
}
