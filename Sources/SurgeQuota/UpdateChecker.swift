import Combine
import Foundation
import QuotaCore

@MainActor
final class UpdateChecker: ObservableObject {
    @Published private(set) var available: String?
    @Published private(set) var checking = false
    @Published private(set) var message: String?
    @Published private(set) var manualVersion: String?
    var onChange: (() -> Void)?

    private let store: UpdateStore
    private let current: UpdateVersion?
    private let now: () -> Date
    private let elapsed: () -> TimeInterval
    private let fetch: @MainActor () async -> UpdateResult
    private let day: TimeInterval = 86_400
    // nil until the app supplies its saved preference. A first false also clears stale discoveries.
    private var enabled: Bool?
    private var suspended = false
    private var storagePaused = false
    private var manual = false
    private var record: UpdateStore.Record?
    private var nextAttempt: TimeInterval = 0
    private var limitedUntil: TimeInterval = 0
    private var request: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var pendingWrite: Task<Void, Error>?

    init(directory: URL, currentVersion: String, now: @escaping () -> Date = { Date() },
         elapsed: (() -> TimeInterval)? = nil,
         fetch: @escaping @MainActor () async -> UpdateResult = { await UpdateTransport.fetch() }) {
        store = UpdateStore(directory: directory)
        current = UpdateVersion(currentVersion)
        self.now = now
        let start = ContinuousClock.now
        self.elapsed = elapsed ?? {
            let duration = start.duration(to: .now).components
            return Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        }
        self.fetch = fetch
    }

    deinit {
        timer?.cancel()
        request?.cancel()
    }

    static func releaseURL(_ version: String) -> URL? {
        guard let parsed = UpdateVersion(version) else { return nil }
        return URL(string: "https://github.com/g2grey/surge-quota/releases/tag/v\(parsed.text)")
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        if value {
            checkIfDue()
        } else {
            cancel()
            available = nil
            manualVersion = nil
            message = nil
            record?.latestVersion = nil
            persist(record)
            onChange?()
        }
    }

    func suspend() {
        suspended = true
        cancel()
        onChange?()
    }

    func resume() {
        suspended = false
        checkIfDue()
    }

    func checkIfDue() {
        guard enabled == true, !suspended, !storagePaused, !checking else { return }
        let delay = max(nextAttempt, limitedUntil) - elapsed()
        if delay > 0 {
            guard timer == nil else { return }
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.timer = nil
                self?.checkIfDue()
            }
        } else {
            start(manual: false)
        }
    }

    func checkNow() {
        guard enabled == true, !suspended else { return }
        if checking {
            manual = true
        } else {
            start(manual: true)
        }
    }

    func ignore(_ version: String) {
        // The open panel keeps its original version even if a newer release arrives in the meantime.
        guard enabled == true, let current, let ignored = UpdateVersion(version), ignored > current,
              var snapshot = record else { return }
        snapshot.ignoredVersion = version
        record = snapshot
        if available == version { available = nil }
        persist(snapshot)
        onChange?()
    }

    private func cancel() {
        timer?.cancel()
        timer = nil
        request?.cancel()
        request = nil
        checking = false
    }

    // Writes outlive the request that queued them, including on a quick off/on toggle.
    @discardableResult
    private func persist(_ snapshot: UpdateStore.Record?) -> Task<Void, Error> {
        let write = Task { [previous = pendingWrite, store] in
            _ = await previous?.result
            if let snapshot { try await store.save(snapshot) }
            else { try await store.clearLatest() }
        }
        pendingWrite = write
        return write
    }

    func finishPendingChanges() async { _ = await pendingWrite?.result }

    private func start(manual: Bool) {
        timer?.cancel()
        timer = nil
        self.manual = manual
        checking = true
        message = nil
        manualVersion = nil
        request = Task { [weak self] in await self?.run() }
        onChange?()
    }

    private func run() async {
        do {
            if case .failure(let error) = await pendingWrite?.result {
                try Task.checkCancellation()
                guard manual else { throw error }
                // Retry only on demand, preserving any newer in-memory limit or ignore decision.
                try await persist(record).value
            }
            try Task.checkCancellation()
            guard let current else { throw StorageError.invalid }
            if record == nil { try await restore(current) }
            try Task.checkCancellation()
            if elapsed() >= limitedUntil && (manual || elapsed() >= nextAttempt) {
                record?.lastAttemptAt = now()
                record?.rateLimitUntil = nil
                nextAttempt = elapsed() + day
                try await persist(record).value
                try Task.checkCancellation()
                let result = await fetch()
                try Task.checkCancellation()
                try await apply(result, current: current)
            } else if manual {
                showLimit()
            }
            storagePaused = false
        } catch {
            guard !Task.isCancelled else { return }
            storagePaused = true
            if manual {
                message = tr("无法安全读写更新记录，已暂停检查。", "Cannot safely access update data. Checks paused.")
            }
        }
        guard !Task.isCancelled else { return }
        request = nil
        checking = false
        checkIfDue()
        onChange?()
    }

    private func restore(_ current: UpdateVersion) async throws {
        let saved = try await store.load()
        try Task.checkCancellation()
        var state = saved
        let date = now()
        if let last = saved.lastAttemptAt, last > date { state.lastAttemptAt = date }
        if let limit = saved.rateLimitUntil {
            state.rateLimitUntil = limit > date ? min(limit, date.addingTimeInterval(day)) : nil
        }
        if let version = saved.latestVersion.flatMap(UpdateVersion.init), version <= current {
            state.latestVersion = nil
        }
        if state != saved {
            try await persist(state).value
            try Task.checkCancellation()
        }
        record = state
        if let last = state.lastAttemptAt {
            nextAttempt = elapsed() + max(0, day + last.timeIntervalSince(date))
        }
        if let limit = state.rateLimitUntil { limitedUntil = elapsed() + limit.timeIntervalSince(date) }
        available = state.latestVersion == state.ignoredVersion ? nil : state.latestVersion
    }

    private func apply(_ result: UpdateResult, current: UpdateVersion) async throws {
        switch result {
        case .limited(let delay):
            limitedUntil = elapsed() + delay
            record?.rateLimitUntil = now().addingTimeInterval(delay)
            try await persist(record).value
            try Task.checkCancellation()
            if manual { showLimit() }
        case .release(let version):
            let newer = version > current ? version.text : nil
            record?.latestVersion = newer
            try await persist(record).value
            try Task.checkCancellation()
            available = newer == record?.ignoredVersion ? nil : newer
            if manual {
                manualVersion = newer
                message = newer == nil ? tr("当前已是最新版本。", "You’re up to date.") : nil
            }
        case .unavailable:
            if manual { message = tr("暂时无法检查更新。", "Couldn’t check for updates.") }
        }
    }

    private func showLimit() {
        let date = now().addingTimeInterval(max(0, limitedUntil - elapsed()))
        let time = date.formatted(date: .abbreviated, time: .standard)
        message = tr("GitHub 请求受限，\(time) 后可重试。", "GitHub rate limit reached. Retry after \(time).")
    }
}
