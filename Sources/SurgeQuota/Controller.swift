import AppKit
import SwiftUI
import QuotaCore
import QuotaSurge
import QuotaPreferences
import ServiceManagement
import UserNotifications

struct UserError: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

@MainActor
final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate, ObservableObject {
    private let client = SurgeClient()
    let preferences = PreferencesModel()
    private var journal: Journal?
    private var revision = 0
    private var owners = Set<String>()
    private var nextTick: Task<Void, Never>?
    private var watcher: Task<Void, Never>?
    private var request: Task<Void, Never>?
    private var rate = RefreshRate()
    private var lastRun = Date.distantPast
    private var failures = 0
    private var editing = false
    private var closing = false
    private var pendingBoundary = false
    private var suspended = false
    private var unresolved = 0
    private var nextBoundary: Date?
    @Published private(set) var state = AppState()
    @Published private(set) var problem: String?
    @Published private(set) var warning: String?
    @Published private(set) var lastSuccess: Date?
    @Published private(set) var degraded = false
    @Published private(set) var refreshing = false
    @Published private(set) var displayDate = Date()
    private var item: NSStatusItem?
    private var strip: StatusStrip?
    private let popover = NSPopover()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--check-connection") {
            Task { await checkConnection() }
            return
        }
        Task {
            do {
                let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true)
                    .appendingPathComponent("Surge Quota", isDirectory: true)
                let journal = try await Task.detached { try Journal(file: StateFile(directory: folder)) }.value
                self.journal = journal
                configureUI()
                configurePreferences()
                apply(await journal.current())
                updateSystemStatus()
                refresh()
                NSWorkspace.shared.notificationCenter.addObserver(
                    self, selector: #selector(woke), name: NSWorkspace.didWakeNotification, object: nil)
                NSWorkspace.shared.notificationCenter.addObserver(
                    self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
                if state.ledger.plans.isEmpty { showSettings() }
            } catch StorageError.locked {
                NSApp.terminate(nil)
            } catch {
                let alert = NSAlert()
                alert.messageText = tr("无法安全打开本地账本", "Can't safely open local data")
                alert.informativeText = tr("原文件已保留。请检查数据目录权限、版本或备份。", "Your files were preserved. Check permissions, format and backups.")
                alert.addButton(withTitle: tr("打开数据目录", "Show data folder"))
                alert.addButton(withTitle: tr("退出", "Quit"))
                if alert.runModal() == .alertFirstButtonReturn,
                   let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                    NSWorkspace.shared.activateFileViewerSelecting([base.appendingPathComponent("Surge Quota")])
                }
                NSApp.terminate(nil)
            }
        }
    }

    /// Local, read-only preflight of the shipped binary. No state directory or policy details.
    private func checkConnection() async {
        let stream = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let listen = Task {
            defer { stream.continuation.finish() }
            try? await client.watch { _ in stream.continuation.yield(true) }
        }
        let deadline = Task {
            try? await Task.sleep(for: .seconds(7))
            stream.continuation.finish()
        }
        let result: Int32
        do {
            let first = try await client.sample()
            var streaming = false
            for await _ in stream.stream { streaming = true; break }
            let next = try await client.sample()
            let paired = next.unknown == 0 && !next.counters.isEmpty && next.counters.values.allSatisfy { counter in next.nodes.contains { $0.id == counter.nodeID } }
            print("snapshot=ok mapping=\(next.counters.isEmpty ? "empty" : paired ? "ok" : "partial") watch=\(streaming ? "ok" : "unavailable") counters=\(first.counters.isEmpty ? "empty" : "present")")
            result = paired && streaming ? 0 : 2
        } catch {
            print("snapshot=failed")
            result = 1
        }
        deadline.cancel()
        listen.cancel()
        await listen.value
        exit(result)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let journal else { return .terminateNow }
        if closing || editing { NSSound.beep(); return .terminateCancel }
        closing = true
        let importing = preferences.cancelImport?()
        nextTick?.cancel()
        watcher?.cancel()
        request?.cancel()
        Task {
            await importing?.value
            await watcher?.value
            await request?.value
            do {
                try await journal.flush()
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                let alert = NSAlert()
                alert.messageText = tr("数据未能保存，仍然退出？", "Changes could not be saved. Quit anyway?")
                alert.addButton(withTitle: tr("取消", "Cancel"))
                alert.addButton(withTitle: tr("退出", "Quit"))
                let quit = alert.runModal() == .alertSecondButtonReturn
                if !quit { closing = false; refresh(); startWatcher() }
                sender.reply(toApplicationShouldTerminate: quit)
            }
        }
        return .terminateLater
    }

    @objc private func willSleep() {
        suspended = true
        nextTick?.cancel()
        request?.cancel()
        Task { try? await journal?.flush() }
    }

    @objc private func woke() {
        suspended = false
        nextBoundary = nil
        pendingBoundary = false
        rate = RefreshRate()
        nextTick?.cancel()
        Task {
            await request?.value
            refresh()
        }
    }

    private func configureUI() {
        let menu = NSMenu()
        let edit = NSMenu(title: tr("编辑", "Edit"))
        for (title, action, key) in [(tr("剪切", "Cut"), "cut:", "x"), (tr("复制", "Copy"), "copy:", "c"),
                                     (tr("粘贴", "Paste"), "paste:", "v"), (tr("全选", "Select All"), "selectAll:", "a"),
                                     (tr("撤销", "Undo"), "undo:", "z")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let appItem = NSMenuItem()
        let editItem = NSMenuItem()
        appItem.submenu = NSMenu(title: "Surge Quota")
        editItem.submenu = edit
        menu.addItem(appItem)
        menu.addItem(editItem)
        NSApp.mainMenu = menu
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        if let button = item.button {
            let strip = StatusStrip()
            button.addSubview(strip)
            button.target = self
            button.action = #selector(togglePanel)
            self.strip = strip
        }
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: Panel(controller: self))
        NotificationCenter.default.addObserver(
            self, selector: #selector(panelClosed), name: NSPopover.didCloseNotification, object: popover)
    }

    private func redraw() {
        displayDate = Date()
        var currentUsage = [UUID: Int64]()
        for plan in state.ledger.plans {
            currentUsage[plan.id] = Meter(plan: plan, state: state, now: displayDate).used
        }
        if preferences.usage != currentUsage { preferences.usage = currentUsage }
        let plans = QuotaText.visible(state.ledger.plans)
        let items = plans.map { Meter(plan: $0, state: state, now: displayDate) }
        if let strip, let button = item?.button {
            let width = strip.update(items, style: state.options.style, paused: problem != nil,
                                     warning: warning != nil || degraded)
            item?.length = width
            strip.frame = NSRect(x: 0, y: 0, width: width, height: NSStatusBar.system.thickness)
            let readings = items.map { "\($0.plan.name) \(QuotaText.percent($0.ratio))" }
            let hint = (["Surge Quota"] + readings + [problem, warning].compactMap { $0 }).joined(separator: " · ")
            button.toolTip = hint
            button.setAccessibilityLabel(hint)
        }
        preferences.connection = problem ?? warning ?? (degraded
            ? tr("实时监听暂停，低频采样中", "Live stream paused · periodic updates")
            : lastSuccess == nil ? tr("正在连接…", "Connecting…") : tr("已连接本机 Surge", "Connected to Surge"))
    }

    @objc private func togglePanel() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item?.button else { return }
        redraw()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        refresh()
    }

    @objc private func panelClosed() { schedule() }

    func showSettings(editID: UUID? = nil, add: Bool = false) {
        popover.performClose(nil)
        updateSystemStatus()
        if let window, window.isVisible, preferences.isEditing || (editID == nil && !add) {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }
        let host = NSHostingController(rootView: PreferencesView(model: preferences, editID: editID, add: add))
        host.sizingOptions = [.minSize]
        let target = window ?? NSWindow(contentRect: .init(x: 0, y: 0, width: 720, height: 600),
                                        styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                        backing: .buffered, defer: false)
        target.title = tr("Surge Quota 设置", "Surge Quota Settings")
        target.isReleasedWhenClosed = false
        target.delegate = self
        let oldSize = target.contentLayoutRect.size
        target.contentViewController = host
        target.contentMinSize = NSSize(width: 640, height: 540)
        target.setContentSize(window == nil ? NSSize(width: 720, height: 600) : oldSize)
        if window == nil { target.center() }
        window = target
        NSApp.activate()
        target.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        _ = preferences.cancelImport?()
        preferences.isEditing = false
    }

    private func apply(_ updated: Snapshot, sample: Sample? = nil) {
        guard updated.revision >= revision else { return }
        revision = updated.revision
        state = updated.state
        if let sample {
            unresolved = sample.unknown
            lastSuccess = sample.date
            problem = nil
            failures = 0
            if preferences.nodes != sample.nodes { preferences.nodes = sample.nodes }
        }
        let plans = state.ledger.plans
        let mapping = Ownership(plans: plans, nodes: preferences.nodes)
        owners = Set(mapping.owners.keys)
        warning = lastSuccess == nil ? nil : Self.mappingWarning(plans, mapping, unknown: unresolved)
        preferences.plans = plans
        preferences.options = state.options
        nextBoundary = plans.map { Cycle(plan: $0, at: sample?.date ?? Date()).end }.min()
        redraw()
        if plans.isEmpty {
            watcher?.cancel()
            rate = RefreshRate()
            degraded = false
        } else { startWatcher() }
        for notice in updated.notices { notify(notice) }
    }

    static func mappingWarning(_ plans: [Plan], _ mapping: Ownership, unknown: Int) -> String? {
        // Unselected proxies are normal. Highlight only problems affecting a configured plan.
        guard !plans.isEmpty else { return nil }
        if !mapping.conflicts.isEmpty {
            let names = plans.filter { mapping.conflictedPlans.contains($0.id) }.map(\.name)
            return ([tr("节点归属冲突", "Overlapping plans")] + names).joined(separator: " · ")
        }
        let active = Set(mapping.owners.values)
        let missing = plans.filter { !active.contains($0.id) }.map(\.name)
        if !missing.isEmpty {
            return ([tr("未匹配到节点", "No matching proxies")] + missing).joined(separator: " · ")
        }
        return unknown > 0 ? tr("有无法识别的节点，已排除", "Unrecognized nodes excluded") : nil
    }

    func refresh() {
        guard request == nil, let journal, !closing, !editing, !suspended else { return }
        nextTick?.cancel()
        let expected = revision
        let started = Date()
        let boundary = pendingBoundary || (nextBoundary.map { $0 <= started && started.timeIntervalSince($0) < 3 } ?? false)
        pendingBoundary = false
        refreshing = true
        request = Task {
            defer {
                refreshing = false
                request = nil
                lastRun = Date()
                schedule()
            }
            do {
                let sample = try await client.sample()
                try Task.checkCancellation()
                let crossed = nextBoundary.map { started < $0 && sample.date >= $0 && sample.date.timeIntervalSince($0) < 3 } ?? false
                guard let snapshot = try await journal.record(sample, revision: expected, boundary: boundary || crossed) else { return }
                apply(snapshot, sample: sample)
                if degraded, let speeds = try? await client.speeds(), !Task.isCancelled {
                    updateRate(speeds)
                }
            } catch {
                if !Task.isCancelled, revision == expected {
                    failures = min(6, failures + 1)
                    problem = Self.message(error)
                    redraw()
                }
            }
        }
    }

    private func schedule() {
        nextTick?.cancel()
        guard !closing, !suspended, request == nil, !editing else { return }
        let now = Date()
        var delay = popover.isShown && rate.interval == 5 ? 1 : rate.interval
        if failures > 0 { delay = min(60, 2 << failures) }
        let normal = max(0.1, Double(delay) - now.timeIntervalSince(lastRun))
        var wait = normal
        var cutoff: Date?
        if let boundary = nextBoundary, boundary > now, boundary.timeIntervalSince(now) <= normal {
            wait = boundary.timeIntervalSince(now)
            cutoff = boundary
        }
        nextTick = Task {
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            if let cutoff {
                let lag = Date().timeIntervalSince(cutoff)
                pendingBoundary = lag >= 0 && lag <= 3
            }
            refresh()
        }
    }

    private func updateRate(_ speeds: [String:Double]) {
        let old = rate.interval
        rate.update(speeds, owners: owners, at: ProcessInfo.processInfo.systemUptime)
        if old != rate.interval { schedule() }
    }

    private func startWatcher() {
        guard watcher == nil, !closing, !state.ledger.plans.isEmpty else { return }
        watcher = Task { [weak self] in
            guard let self else { return }
            var backoff = 2
            defer {
                watcher = nil
                if !closing && !state.ledger.plans.isEmpty { startWatcher() }
            }
            while !Task.isCancelled {
                let start = ContinuousClock.now
                do {
                    try await client.watch { [weak self] values in
                        Task { @MainActor [weak self] in
                            guard let self, !self.closing, !self.state.ledger.plans.isEmpty else { return }
                            if self.degraded { self.degraded = false; self.redraw() }
                            self.updateRate(values)
                        }
                    }
                } catch { /* Disconnects use the same backoff as an unexpected EOF. */ }
                if Task.isCancelled { break }
                degraded = true
                rate = RefreshRate()
                redraw()
                schedule()
                if start.duration(to: .now) > .seconds(30) { backoff = 2 }
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(60, backoff * 2)
            }
        }
    }

    private func configurePreferences() {
        preferences.onDiscover = { [weak self] in
            guard let self else { throw CancellationError() }
            let result = try await self.client.discover()
            try Task.checkCancellation()
            self.preferences.nodes = result.nodes
            return result.rows
        }
        preferences.onReadUsage = { [weak self] ids in
            guard let self else { throw CancellationError() }
            return try await self.client.readUsage(ids)
        }
        preferences.onReadLink = { [weak self] text in
            guard let self else { throw CancellationError() }
            let result = try await self.client.readLink(text)
            try Task.checkCancellation()
            self.preferences.nodes = result.nodes
            return result.rows
        }
        preferences.onImport = { [weak self] selections in
            guard let self else { throw CancellationError() }
            try await self.perform {
                let sample = try await self.client.prepareImport(selections)
                try Task.checkCancellation()
                return .addPlans(selections, sample)
            }
        }
        preferences.onSave = { [weak self] plan, used in
            guard let self else { return }
            try await self.perform {
                let prior = self.state.ledger.plans.first { $0.id == plan.id }
                let rebind = prior.map {
                    $0.nodeIDs != plan.nodeIDs || $0.groupIDs != plan.groupIDs || $0.prefixes != plan.prefixes
                } ?? false
                let changedQuota = prior.map { $0.quota != plan.quota } == true
                    && self.state.ledger.accounts[plan.id]?.calibrated == true
                let sample: Sample?
                if used != nil || rebind || changedQuota {
                    sample = try await self.client.sample()
                } else if prior == nil && !self.state.ledger.plans.isEmpty {
                    sample = try? await self.client.sample()
                } else { sample = nil }
                return .save(plan, used, sample)
            }
        }
        preferences.onRemove = { [weak self] id in try await self?.perform { .delete(id) } }
        preferences.onOrder = { [weak self] ids in try await self?.perform { .order(ids) } }
        preferences.onOptions = { [weak self] options in
            guard let self else { return }
            try await self.setOptions(options)
        }
        preferences.onRetry = { [weak self] in self?.refresh() }
    }

    private func perform(_ build: () async throws -> Edit) async throws {
        guard !editing, !closing, let journal else {
            throw UserError(tr("请稍后重试", "Please try again shortly"))
        }
        editing = true
        nextTick?.cancel()
        defer { editing = false; schedule() }
        do {
            await request?.value
            let change = try await build()
            let updated = try await journal.edit(change, now: Date())
            switch change {
            case .save(_, _, let sample?), .addPlans(_, let sample):
                lastRun = Date()
                apply(updated, sample: sample)
            default: apply(updated)
            }
        } catch let error as ImportError {
            throw error
        } catch {
            throw UserError(Self.message(error))
        }
    }

    private func setOptions(_ desired: Options) async throws {
        defer { updateSystemStatus() }
        do {
            try await SystemOptions.shared.apply(desired, from: state.options) {
                try await perform { .options(desired) }
            }
        } catch let error as UserError {
            throw error
        } catch {
            throw UserError(Self.message(error))
        }
    }

    private func updateSystemStatus() {
        preferences.loginStatus = SystemOptions.loginDescription(SMAppService.mainApp.status)
        guard Bundle.main.bundleIdentifier != nil else { return }
        Task {
            switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .authorized, .provisional: preferences.notificationStatus = tr("系统允许通知", "Notifications allowed")
            case .denied: preferences.notificationStatus = tr("已被系统禁用", "Disabled in System Settings")
            default: preferences.notificationStatus = tr("开启时再请求权限", "Permission requested when enabled")
            }
        }
    }

    private func notify(_ notice: Notice) {
        guard state.options.reminders.enabled, Bundle.main.bundleIdentifier != nil,
              let account = state.ledger.accounts[notice.planID],
              let plan = state.ledger.plans.first(where: { $0.id == notice.planID }) else { return }
        let content = UNMutableNotificationContent()
        content.title = plan.name
        switch notice.kind {
        case .empty: content.body = tr("本期流量已耗尽", "Allowance exhausted")
        case .low: content.body = tr("本期剩余流量较低", "Low remaining allowance")
        case .fast: content.body = tr("流量消耗快于周期进度", "Usage is ahead of schedule")
        }
        let key = "\(notice.planID)-\(account.cycle.start.timeIntervalSince1970)-\(notice.kind.rawValue)"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: key, content: content, trigger: nil)) { _ in }
    }

    private static func message(_ error: Error) -> String {
        if let detail = error as? UserError { return detail.localizedDescription }
        if let surge = error as? SurgeError {
            switch surge {
            case .offline: return tr("无法连接，请检查 Surge 是否运行", "Check that Surge is running")
            case .unavailable: return tr("未找到 Surge Mac 命令行工具", "Surge CLI not found")
            case .timeout: return tr("Surge 响应超时，稍后自动重试", "Surge timed out · retrying")
            case .incompatible: return tr("无法识别统计格式，请检查 Surge 版本", "Unrecognized statistics · check Surge version")
            }
        }
        if error is StorageError { return tr("无法保存，请检查磁盘和目录权限", "Cannot save. Check disk space and permissions.") }
        if error is LedgerError { return tr("统计或设置无效，已保留上次记录", "Invalid reading or settings. Previous data retained.") }
        return tr("操作未完成，请检查系统设置后重试", "Check System Settings and try again")
    }
}
