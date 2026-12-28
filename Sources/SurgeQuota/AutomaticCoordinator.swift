import Foundation
import QuotaCore
import QuotaSurge
import QuotaPreferences

struct AutomaticReview {
    let grant: AutoGrant
    let source: ProviderSource
    let stamp: EditStamp
    let id: UUID
    let local, provider: Int64
    let overLimit: Bool
    let update, checked, deadline: Date
    var progress: UsageProgress?

    func valid(at now: Date) -> Bool { progress != nil && now >= checked && now < deadline }
}

/// One shared resource scan, followed by serial, independently authorized checks.
/// No network wait holds the controller's edit lock.
@MainActor final class AutomaticCoordinator {
    private weak var owner: Controller?
    private let client: SurgeClient
    private let journal: Journal
    private let bridge: PreferencesBridge
    private var task: Task<Void, Never>?
    private var lastPoll: ContinuousClock.Instant?
    private var sampled = false
    private var pauses = [UUID: Pause]()
    private var capture: Ledger?
    private var samples: [Sample] = []
    private(set) var reviews: [UUID:AutomaticReview] = [:] {
        didSet { owner?.objectWillChange.send() }
    }

    private(set) var submitting: UUID? {
        didSet { owner?.objectWillChange.send() }
    }

    func dismiss(_ id: UUID) {
        guard submitting == nil else { return }
        reviews[id] = nil
    }

    func revoke(_ id: UUID) {
        interrupt()
        reviews[id] = nil
    }

    func confirm(_ id: UUID) async {
        guard submitting == nil, let owner, owner.canAutomate,
              let review = reviews[id], review.valid(at: Date()) else { return }
        submitting = id
        defer { submitting = nil }
        do { try await owner.confirmAutomatic(review) }
        catch let error as UserError where error.code == .busy { return }
        catch { reviews[id]?.progress = nil }
    }

    init(owner: Controller, client: SurgeClient, journal: Journal) {
        self.owner = owner
        self.client = client
        self.journal = journal
        bridge = owner.preferences.bridge
    }

    func wait() async { await task?.value }

    func interrupt() {
        task?.cancel()
    }

    func suspend() {
        interrupt()
        sampled = false
        lastPoll = nil
        for id in reviews.keys { reviews[id]?.progress = nil }
    }

    func sync(_ state: AppState, sample: Sample?, versions: [UUID:Int]) {
        if let sample, capture != nil {
            if samples.count < 64 { samples.append(sample) } else { interrupt() }
        }
        for (id, var review) in reviews {
            guard let plan = state.ledger.plans.first(where: { $0.id == id }),
                  state.ledger.accounts[id]?.grant == review.grant,
                  review.stamp.matches(plan, version: versions[id, default: 0], now: Date()) else {
                reviews[id] = nil
                continue
            }
            if state.ledger.accounts[id]?.uncertain == true {
                reviews[id]?.progress = nil
            } else if let sample, review.progress != nil {
                do { try review.progress?.observe(sample, plans: state.ledger.plans) }
                catch { review.progress = nil }
                reviews[id] = review
            }
        }
        let accounts = state.ledger.accounts
        let enabled = Set(accounts.compactMap { $0.value.grant == nil ? nil : $0.key })
        if bridge.automatic != enabled { bridge.automatic = enabled }
        let checked = accounts.compactMapValues(\.checkedAt)
        let adjusted = accounts.compactMapValues(\.adjustedAt)
        let amounts = accounts.compactMapValues(\.adjustment)
        if checked != bridge.checkedAt { bridge.checkedAt = checked }
        if adjusted != bridge.adjustedAt { bridge.adjustedAt = adjusted }
        if amounts != bridge.adjustment { bridge.adjustment = amounts }
        for id in bridge.autoMessage.keys {
            // sync runs before redraw publishes the new calibration timestamps.
            if !enabled.contains(id) || bridge.calibratedAt[id] != accounts[id]?.lastCalibratedAt {
                pauses[id] = nil
                bridge.autoMessage[id] = nil
            }
        }
        if !bridge.paused.isSubset(of: enabled) { bridge.paused.formIntersection(enabled) }
    }

    func didSample() {
        sampled = true
        if let owner {
            for (id, pause) in pauses {
                guard let account = owner.state.ledger.accounts[id], let grant = account.grant,
                      let plan = owner.state.ledger.plans.first(where: { $0.id == id }) else { continue }
                let stamp = EditStamp(plan: plan, version: owner.preferences.editVersions[id, default: 0], now: Date())
                guard (try? requireAvailable(id, grant, stamp)) != nil else { continue }
                if bridge.autoMessage[id] == pause.message { bridge.autoMessage[id] = nil }
                pauses[id] = nil
            }
        }
        pollIfDue()
    }

    private enum Pause: Error {
        case cycle, counters, ownership, uncalibrated, connection
        var message: String {
            switch self {
            case .connection:
                return tr("暂时无法读取本机 Surge 数据，请稍后重试。", "Local Surge data is unavailable. Try again later.")
            case .cycle:
                return tr("等待本期首次有效采样。", "Waiting for the first valid sample after reset.")
            case .counters:
                return tr("本机计数不连续，请核对本期用量。", "Local counters were interrupted. Check current usage.")
            case .ownership:
                return tr("无法确认节点归属，请核对套餐匹配规则。", "Cannot verify proxy ownership. Check the plan’s matching rules.")
            case .uncalibrated:
                return tr("请先校准本期用量。", "Set usage for this cycle first.")
            }
        }
    }

    private func requireAvailable(_ id: UUID, _ grant: AutoGrant, _ stamp: EditStamp) throws {
        guard let owner, sampled, owner.canAutomate, !Task.isCancelled, !bridge.paused.contains(id),
              let plan = owner.state.ledger.plans.first(where: { $0.id == id }),
              let account = owner.state.ledger.accounts[id], account.grant == grant else { throw CancellationError() }
        let now = Date()
        guard account.cycle == Cycle(plan: plan, at: now) else { throw Pause.cycle }
        guard stamp.matches(plan, version: owner.preferences.editVersions[id, default: 0], now: now)
        else { throw CancellationError() }
        guard grant.matches(plan) else { throw ImportError.changedSource }
        guard !owner.conflicts.contains(id), !owner.missing.contains(id) else { throw Pause.ownership }
        guard account.calibrated else { throw Pause.uncalibrated }
        guard !account.uncertain else { throw Pause.counters }
    }

    private func resourceUpdates() async throws -> [String:Date] {
        do { return try await client.resourceEvents() }
        catch SurgeError.incompatible { throw UserError(Self.incompatibleResources) }
    }

    func updateTime(for resource: String) async throws -> Date {
        guard let time = try await resourceUpdates()[resource] else { throw UserError(Self.noTime) }
        return time
    }

    private func verifyEvent(_ grant: AutoGrant, update: Date) async throws {
        guard try await updateTime(for: grant.resource) == update else { throw CancellationError() }
    }

    func pollIfDue(at time: ContinuousClock.Instant = .now) {
        guard sampled, let owner, owner.canAutomate, task == nil,
              !bridge.automatic.subtracting(bridge.paused).isEmpty,
              lastPoll.map({ $0.duration(to: time) >= .seconds(60) }) ?? true else { return }
        lastPoll = time
        task = Task {
            defer { task = nil }
            let updates: [String:Date]
            let unavailable: String
            do {
                updates = try await resourceUpdates()
                unavailable = Self.noTime
            } catch {
                updates = [:]
                unavailable = (error as? UserError)?.localizedDescription ?? Pause.connection.message
            }
            for plan in owner.state.ledger.plans {
                guard !Task.isCancelled, owner.canAutomate else { return }
                let id = plan.id
                guard let grant = owner.state.ledger.accounts[id]?.grant, !bridge.paused.contains(id) else { continue }
                guard let update = updates[grant.resource] else {
                    if reviews[id] != nil { reviews[id]?.progress = nil }
                    bridge.autoMessage[id] = unavailable
                    continue
                }
                if let review = reviews[id], review.update != update { reviews[id]?.progress = nil }
                await check(plan, grant: grant, update: update)
            }
        }
    }

    nonisolated static let noTime = tr("未找到此订阅的有效更新时间，请在 Surge 中检查订阅状态。",
                                       "No valid update time was found for this subscription. Check its status in Surge.")
    nonisolated static let incompatibleResources = tr("无法识别 Surge 的资源列表格式，请检查 Surge 版本。",
                                                      "Unrecognized Surge resource list format. Check your Surge version.")
    static let changed = tr("订阅来源已变更，请关闭后重新确认。", "Source changed. Turn this off and confirm the source again.")
    static let waitForCycle = tr("订阅须在本期开始超过 1 小时后成功更新一次。也可以手动核对。",
                                 "Waiting for a successful update more than one hour after reset. You can check manually.")

    private func check(_ plan: Plan, grant: AutoGrant, update: Date) async {
        guard let owner else { return }
        let id = plan.id
        let stamp = EditStamp(plan: plan, version: owner.preferences.editVersions[id, default: 0], now: Date())
        defer { capture = nil; samples.removeAll() }
        do {
            try requireAvailable(id, grant, stamp)
            let cycle = Cycle(plan: plan, at: Date())
            guard try await journal.reserve(id: id, grant: grant, update: update, now: Date(),
                                            stamp: stamp, preflight: true) else {
                if update <= cycle.start.addingTimeInterval(3600) { bridge.autoMessage[id] = Self.waitForCycle }
                else if [Self.noTime, Self.incompatibleResources, Pause.connection.message, Self.waitForCycle]
                    .contains(bridge.autoMessage[id] ?? "") { bridge.autoMessage[id] = nil }
                return
            }
            try requireAvailable(id, grant, stamp)
            let plans = owner.state.ledger.plans
            let source = try await client.providerSource(for: id, plans: plans)
            guard source.resource == grant.resource, source.binding == grant.binding else { throw ImportError.changedSource }
            let reading = try await client.readProvider(source, plans: plans) { [weak self] sample in
                guard let self else { throw CancellationError() }
                try await self.reserve(id, grant: grant, stamp: stamp, update: update, sample: sample)
            }
            try requireAvailable(id, grant, stamp)
            try await complete(plan, grant: grant, stamp: stamp, update: update, source: source, reading: reading)
        } catch {
            guard !Task.isCancelled, bridge.automatic.contains(id) else { return }
            switch error {
            case is CancellationError: return
            case let pause as Pause:
                pauses[id] = pause
                bridge.autoMessage[id] = pause.message
            case let issue as UserError:
                bridge.autoMessage[id] = issue.localizedDescription
            case ImportError.mismatch, ImportError.conflict:
                reviews[id]?.progress = nil
                pauses[id] = .ownership
                bridge.autoMessage[id] = Pause.ownership.message
            case LedgerError.staleEdit: return
            case is StorageError:
                bridge.autoMessage[id] = tr("授权记录不可用，请关闭后重新确认。", "Consent record unavailable. Turn this off and confirm again.")
            case ImportError.changedSource:
                reviews[id] = nil
                bridge.autoMessage[id] = Self.changed
            case is SurgeError:
                pauses[id] = .connection
                bridge.autoMessage[id] = Pause.connection.message
            case ImportError.allowance:
                bridge.autoMessage[id] = tr("总额度不一致，请核对 GB 和 GiB。", "Allowances differ. Check GB and GiB.")
            case ImportError.incomplete, is TextUsage:
                bridge.autoMessage[id] = tr("用量不完整，已保留本机估算。", "Usage is incomplete. The local estimate is unchanged.")
            case ImportError.unavailable:
                bridge.autoMessage[id] = tr("读取失败或订阅已过期，已保留本机估算。", "Fetch failed or subscription expired. Local estimate kept.")
            default:
                bridge.autoMessage[id] = tr("用量不完整、归属或额度不符，请核对 GB 和 GiB。", "Incomplete data, proxy or allowance mismatch. Check GB and GiB.")
            }
        }
    }

    private func reserve(_ id: UUID, grant: AutoGrant, stamp: EditStamp, update: Date, sample: Sample) async throws {
        guard let owner else { throw CancellationError() }
        try requireAvailable(id, grant, stamp)
        try await verifyEvent(grant, update: update)
        try requireAvailable(id, grant, stamp)
        var preview = owner.state.ledger
        try preview.ingest(sample)
        guard preview.accounts[id]?.uncertain == false else { throw Pause.counters }
        guard try await journal.reserve(id: id, grant: grant, update: update, now: Date(), stamp: stamp)
        else { throw CancellationError() }
        try requireAvailable(id, grant, stamp)
        capture = owner.state.ledger
    }

    private func complete(_ plan: Plan, grant: AutoGrant, stamp: EditStamp, update: Date,
                          source: ProviderSource, reading: ProviderReading) async throws {
        guard let owner, let original = capture else { throw CancellationError() }
        let id = plan.id
        let anchor = reading.anchor
        let plans = original.plans
        let verified = try await client.prepareCalibration(source, plans: plans)
        try await verifyEvent(grant, update: update)
        try requireAvailable(id, grant, stamp)
        var pending: AutomaticReview?
        let action = try await owner.commitAutomatic(stamp: stamp) {
            try self.requireAvailable(id, grant, stamp)
            guard reading.expiresAt.map({ $0 > Date() }) ?? true else { throw ImportError.unavailable }
            // A regular read can finish while the anchor's mapping is still being decoded.
            // Replay in sample order, including every intermediate reset or disappearance.
            var preview = original
            for sample in self.samples where sample.date < anchor.date { try preview.ingest(sample) }
            try preview.ingest(anchor)
            guard let account = preview.accounts[id], !account.uncertain, account.calibrated,
                  account.sampledAt == anchor.date else { throw Pause.counters }
            var progress = try UsageProgress(plan: plan, plans: plans, used: reading.used, anchor: anchor)
            var latest = anchor
            for sample in (self.samples + [verified]).sorted(by: { $0.date < $1.date }) where sample.date >= anchor.date {
                do { try progress.observe(sample, plans: plans) }
                catch ImportError.changedSource { throw Pause.counters }
                latest = sample
            }
            pending = AutomaticReview(grant: grant, source: source, stamp: stamp, id: id, local: account.used,
                                      provider: reading.used, overLimit: reading.overLimit, update: update, checked: anchor.date,
                                      deadline: min(account.cycle.end, reading.expiresAt ?? .distantFuture), progress: progress)
            return AutomaticReading(id: id, grant: grant, update: update, anchor: anchor, expiry: reading.expiresAt,
                                    local: account.used, provider: reading.used, advanced: progress.used, sample: latest)
        }
        guard !Task.isCancelled else { return }
        reviews[id] = action == .review ? pending : nil
        bridge.autoMessage[id] = nil
    }
}
