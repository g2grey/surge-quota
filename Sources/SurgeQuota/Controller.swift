import AppKit
import SwiftUI
import QuotaCore
import QuotaSurge
import QuotaPreferences
import ServiceManagement
import UserNotifications

struct UserError: LocalizedError {
    let errorDescription: String?
    let code: AgentFailure
    init(_ description: String, code: AgentFailure = .failed) {
        errorDescription = description
        self.code = code
    }
}

@MainActor
final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate, ObservableObject {
    private let client: SurgeClient
    private(set) var automatic: AutomaticCoordinator!
    var canAutomate: Bool {
        !closing && !suspended && !editing && problem == nil && lastSuccess != nil &&
        !preferences.isEditing && preferences.quick == nil && provider == nil && !preferences.bridge.busy
    }
    private var agentServer: AgentServer?
    private var directory: URL?
    private var tickets = CalibrationTickets()
    private var provider: ProviderCheck?
    private(set) var conflicts = Set<UUID>()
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
    private var emptyConnection: String?
    @Published private var editing = false
    @Published private var closing = false
    @Published private var suspended = false
    private var unresolved = 0
    private var resets = ResetSchedule()
    @Published private(set) var state = AppState()
    @Published private(set) var problem: String?
    @Published private(set) var warning: String?
    @Published private(set) var lastSuccess: Date?
    @Published private(set) var degraded = false
    @Published private(set) var refreshing = false
    @Published private(set) var displayDate = Date()
    private(set) var item: NSStatusItem?
    private var checker: UpdateChecker?
    private var updateGeneration = 0
    private var feedbackTask: Task<Void, Never>?
    private var nextPanelError: String?
    private var panelSession = UUID()
    @Published private(set) var panelError: String?
    @Published private(set) var panelVersion: String?
    @Published private(set) var panelFeedback: CalibrationFeedback?
    private var unmatched = Set<UUID>()
    var missing: Set<UUID> { problem == nil && lastSuccess != nil ? unmatched : [] }

    enum Pending { case settings(SettingsTarget), quit }
    @Published private(set) var pending: Pending?

    private var lifecycle = SettingsLifecycle()
    private var confirmedPauses: Set<UUID>?
    var quittingWithPause: Bool {
        if case .quit = pending { return !preferences.bridge.paused.isEmpty }
        return false
    }

    var access: MenuAccess {
        let bridge = preferences.bridge
        return MenuAccess(editor: preferences.isEditing, dirty: bridge.dirty, busy: bridge.busy,
                          confirming: bridge.confirming || pending != nil, preview: bridge.preview,
                          paused: !bridge.paused.isEmpty, quick: preferences.quick != nil,
                          quickDirty: preferences.quickDirty, quickSaving: preferences.quickSaving,
                          saving: editing, closing: closing, suspended: suspended,
                          sampling: refreshing, empty: state.ledger.plans.isEmpty)
    }
    private var strip: StatusStrip?
    private lazy var popover = NSPopover()
    private var window: NSWindow?

    init(client: SurgeClient = SurgeClient()) {
        self.client = client
        super.init()
    }

    func attach(file: StateFile, directory: URL, updates: UpdateChecker? = nil) async throws {
        let journal = try await Task.detached { try Journal(file: file) }.value
        self.journal = journal
        self.directory = directory
        automatic = AutomaticCoordinator(owner: self, client: client, journal: journal)
        configurePreferences()
        configureProvider()
        apply(await journal.current())
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.0"
        configureUpdates(updates ?? UpdateChecker(directory: directory, currentVersion: version))
        startAgent()
    }

    private func startAgent() {
        guard let directory else { return }
        agentServer = try? AgentServer(directory: directory) { [weak self] request in
            guard let self else { return .error(.busy) }
            return await self.handle(request)
        }
        preferences.agentUnavailable = agentServer == nil
    }

    func stopServices() {
        closing = true
        automatic?.suspend()
        checker?.suspend()
        agentServer?.stop()
        tickets = CalibrationTickets()
        provider = nil
        nextTick?.cancel()
        watcher?.cancel()
        request?.cancel()
    }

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
                let file = try await Task.detached { try StateFile(directory: folder) }.value
                try await attach(file: file, directory: folder)
                configureUI()
                redraw()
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

    func needsQuitConfirmation(acknowledged: Set<UUID>?) -> Bool {
        let bridge = preferences.bridge
        return bridge.dirty || bridge.preview || (!bridge.paused.isEmpty && acknowledged != bridge.paused)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard journal != nil else { return .terminateNow }
        let acknowledged = confirmedPauses
        confirmedPauses = nil
        guard sender.modalWindow == nil, access.quit != .blocked else { NSSound.beep(); return .terminateCancel }
        if access.quickDirty {
            pending = .quit
            return .terminateCancel
        }
        if needsQuitConfirmation(acknowledged: acknowledged), !confirmDiscard(quitting: true) {
            return .terminateCancel
        }
        stopServices()
        let importing = preferences.cancelImport?()
        let checking = preferences.cancelProvider?()
        Task {
            await checking?.value
            await checker?.finishPendingChanges()
            await importing?.value
            do {
                try await finishServices()
                sender.reply(toApplicationShouldTerminate: true)
            } catch {
                let alert = NSAlert()
                alert.messageText = tr("数据未能保存，仍然退出？", "Changes could not be saved. Quit anyway?")
                alert.addButton(withTitle: tr("取消", "Cancel"))
                alert.addButton(withTitle: tr("退出", "Quit"))
                NSApp.activate()
                let quit = alert.runModal() == .alertSecondButtonReturn
                if !quit { resumeAfterCancelledQuit() }
                sender.reply(toApplicationShouldTerminate: quit)
            }
        }
        return .terminateLater
    }

    func resumeAfterCancelledQuit() {
        guard closing else { return }
        closing = false
        if !suspended { checker?.resume() }
        startAgent()
        refresh()
        startWatcher()
    }

    // Called after stopServices. The automatic task can itself be waiting for a
    // regular sample, so drain both before the final journal write.
    func finishServices() async throws {
        await watcher?.value
        await request?.value
        await automatic?.wait()
        try await journal?.flush()
    }

    @objc private func willSleep() {
        suspended = true
        automatic?.suspend()
        checker?.suspend()
        tickets = CalibrationTickets()
        _ = preferences.cancelProvider?()
        provider = nil
        nextTick?.cancel()
        request?.cancel()
        Task { try? await journal?.flush() }
    }

    @objc private func woke() {
        suspended = false
        if !closing { checker?.resume() }
        resets.woke(at: Date())
        redraw()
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
        if let app = appItem.submenu { installCommands(in: app) }
        editItem.submenu = edit
        menu.addItem(appItem)
        menu.addItem(editItem)
        let file = NSMenu(title: tr("窗口", "Window"))
        file.addItem(withTitle: tr("关闭", "Close"), action: #selector(closeTopWindow), keyEquivalent: "w").target = self
        file.addItem(withTitle: tr("最小化", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        let windowItem = NSMenuItem()
        windowItem.submenu = file
        menu.addItem(windowItem)
        NSApp.mainMenu = menu
        NSApp.windowsMenu = file
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        if let button = item.button {
            let strip = StatusStrip()
            button.addSubview(strip)
            button.target = self
            button.action = #selector(togglePanel)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            self.strip = strip
        }
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: Panel(controller: self))
        NotificationCenter.default.addObserver(
            self, selector: #selector(panelClosed), name: NSPopover.didCloseNotification, object: popover)
    }

    private func redraw() {
        displayDate = Date()
        var currentUsage = [UUID: Int64]()
        var calibrated = [UUID: Date]()
        var issues = [UUID: Date]()
        var notices = [UUID: String]()
        var matching = Set<UUID>()
        for plan in state.ledger.plans {
            let meter = Meter(plan: plan, state: state, now: displayDate)
            let presentation = Meter(plan: plan, state: state, now: displayDate, conflict: conflicts.contains(plan.id))
            if let issue = MeterIssue(presentation, missing: missing.contains(plan.id)) {
                notices[plan.id] = issue.title
                if issue.matching { matching.insert(plan.id) }
            }
            currentUsage[plan.id] = meter.used
            calibrated[plan.id] = meter.lastCalibratedAt
            issues[plan.id] = meter.issueAt
        }
        let bridge = preferences.bridge
        let status: PreferencesBridge.SampleStatus = lastSuccess == nil ? .waiting : problem == nil ? .current : .stale
        if bridge.sampleStatus != status { bridge.sampleStatus = status }
        if bridge.notices != notices { bridge.notices = notices }
        if bridge.checkMatching != matching { bridge.checkMatching = matching }
        if bridge.calibratedAt != calibrated { bridge.calibratedAt = calibrated }
        if bridge.issueAt != issues { bridge.issueAt = issues }
        if preferences.usage != currentUsage { preferences.usage = currentUsage }
        let plans = QuotaText.visible(state.ledger.plans)
        let items = plans.map { Meter(plan: $0, state: state, now: displayDate, conflict: conflicts.contains($0.id)) }
        if let strip, let button = item?.button {
            let width = strip.update(items, style: state.options.style, paused: problem != nil,
                                     warning: warning != nil || degraded,
                                     warningColors: state.options.warningColors && lastSuccess != nil, missing: missing,
                                     options: state.options)
            item?.length = width
            strip.frame = NSRect(x: 0, y: 0, width: width, height: NSStatusBar.system.thickness)
            var readings = items.map { $0.plan.name + "  " + MeterPresentation.hint($0, missing: missing.contains($0.id)) }
            if readings.isEmpty { readings.append("Surge Quota") }
            if let problem {
                readings.append(problem)
                if let last = lastSuccess ?? items.compactMap(\.sampled).max() {
                    readings.append(tr("最近采样 ", "Last sample ") + last.formatted())
                }
            } else if degraded {
                readings.append(tr("实时监听暂停，定时采样仍在运行", "Live stream paused · periodic updates active"))
            } else if let warning, missing.isEmpty && conflicts.isEmpty { readings.append(warning) }
            let hint = readings.joined(separator: "\n")
            button.toolTip = hint
            button.setAccessibilityLabel(hint)
        }
        let connection: String
        if state.ledger.plans.isEmpty {
            connection = problem ?? emptyConnection ?? (preferences.nodes.isEmpty
                ? tr("添加套餐后开始监测", "Monitoring starts after adding a plan")
                : tr("已读取本机节点", "Local proxies loaded"))
        } else {
            connection = problem ?? warning ?? (degraded
                ? tr("实时监听暂停，低频采样中", "Live stream paused · periodic updates")
                : lastSuccess == nil ? tr("正在连接…", "Connecting…") : tr("已连接本机 Surge", "Connected to Surge"))
        }
        if preferences.connection != connection { preferences.connection = connection }
    }

    @objc private func togglePanel() {
        guard let button = item?.button, !closing else { return }
        let event = NSApp.currentEvent
        if event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true {
            guard access.canShowMenu else { return }
            if popover.isShown { popover.performClose(nil) }
            contextMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
            return
        }
        if popover.isShown { popover.performClose(nil); return }
        showPanel(button)
    }

    private func showPanel(_ button: NSStatusBarButton) {
        preparePanel()
        redraw()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        refresh()
    }

    func preparePanel() {
        // Snapshot before firing a due check. Never shift controls under the pointer.
        panelVersion = checker?.available
        panelError = nextPanelError
        nextPanelError = nil
        checker?.checkIfDue()
    }

    @objc private func panelClosed() {
        // A system dismissal can bypass popoverShouldClose. In that case keep
        // the draft alive until AppKit has finished delivering the secondary click.
        if (access.quickDirty || access.quickSaving), secondaryClickOnStatusItem {
            Task { [weak self] in
                guard let self, let button = item?.button, !popover.isShown, !closing else { return }
                showPanel(button)
            }
            return
        }
        panelSession = UUID()
        pending = nil
        panelFeedback = nil
        preferences.closeQuick()
        schedule()
    }

    func changeStyle(_ style: QuotaCore.MenuStyle) async {
        guard access.styleAllowed, state.options.style != style else { return }
        do {
            try await perform {
                var options = state.options
                options.style = style
                return .options(options)
            }
            nextPanelError = nil
        } catch {
            nextPanelError = tr("显示样式未能保存，已保留原样。", "Couldn't save the display style. Previous style kept.")
        }
    }

    func beginQuick(_ plan: Plan) {
        guard access.canNavigate, !access.keepEditor, !editing, preferences.quick == nil else { return }
        panelSession = UUID()
        panelFeedback = nil
        preferences.beginQuick(plan)
    }

    var matchingTarget: SettingsTarget {
        let ids = missing.union(conflicts)
        if ids.count == 1, let id = ids.first { return .matching(id) }
        return .plans
    }

    func showMatching() { showSettings(matchingTarget) }

    func resolvePending(discard: Bool) {
        guard let target = pending else { return }
        pending = nil
        guard discard, !preferences.quickSaving else { return }
        preferences.closeQuick()
        switch target {
        case .quit:
            confirmedPauses = preferences.bridge.paused
            NSApp.terminate(nil)
            confirmedPauses = nil
        case let .settings(target): showSettings(target)
        }
    }

    func showSettings(_ destination: SettingsTarget = .resume) {
        guard access.canNavigate, pending == nil else { return }
        if preferences.quickDirty {
            pending = .settings(destination)
            return
        }
        preferences.closeQuick()
        if popover.isShown { popover.performClose(nil) }
        updateSystemStatus()
        if state.ledger.plans.isEmpty, emptyConnection == nil, problem == nil {
            checkEmptyInstallation(requireRunning: false)
        }
        front(prepareSettingsWindow(destination))
    }

    /// Build or reuse the settings content without activating the app.
    func prepareSettingsWindow(_ destination: SettingsTarget) -> NSWindow {
        if let window, window.contentViewController != nil,
           access.keepEditor || destination == .resume {
            if access.keepEditor && destination != .resume { showBusyHint() }
            return window
        }
        let host = NSHostingController(rootView: PreferencesView(model: preferences, destination: destination))
        // A wrapped explanation can measure as one character per line at the
        // minimum proposed width. The window owns its explicit minimum size.
        host.sizingOptions = []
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
        return target
    }

    private func front(_ target: NSWindow) {
        lifecycle.open()
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if NSApp.isHidden { NSApp.unhide(nil) }
        if target.isMiniaturized { target.deminiaturize(nil) }
        NSApp.activate()
        target.makeKeyAndOrderFront(nil)
        target.attachedSheet?.makeKey()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let window, window.contentViewController != nil, !closing else { return true }
        front(window)
        return false
    }

    @objc func closeTopWindow() {
        guard let window, window.contentViewController != nil else { return }
        if NSApp.keyWindow is NSColorPanel { NSApp.keyWindow?.performClose(nil); return }
        guard window.isVisible, !window.isMiniaturized else { return }
        if window.attachedSheet != nil {
            preferences.bridge.closeRequest += 1
        } else {
            window.performClose(nil)
        }
    }

    private func showBusyHint() {
        preferences.bridge.hint = tr("请先完成当前操作", "Finish the current operation first")
    }

    private func confirmDiscard(quitting: Bool = false) -> Bool {
        let bridge = preferences.bridge
        bridge.confirming = true
        defer { bridge.confirming = false }
        if let window, window.contentViewController != nil { front(window) }
        else { NSApp.activate() }
        let previewOnly = !quitting && bridge.preview && !bridge.dirty
        let alert = NSAlert()
        alert.messageText = quitting ? tr("退出 Surge Quota？", "Quit Surge Quota?")
            : previewOnly ? tr("放弃本次读数？", "Discard this reading?") : tr("放弃本次更改？", "Discard changes?")
        var consequences = [String]()
        if bridge.dirty { consequences.append(tr("未保存的输入将丢失。", "Unsaved input will be lost.")) }
        if bridge.preview { consequences.append(tr("本次读数将被放弃，本机用量不变。", "This preview will be discarded without changing usage.")) }
        if quitting && !bridge.paused.isEmpty { consequences.append(Self.pauseRisk) }
        alert.informativeText = consequences.joined(separator: "\n")
        alert.addButton(withTitle: quitting ? tr("取消退出", "Cancel")
            : previewOnly ? tr("继续核对", "Keep Reviewing") : tr("继续编辑", "Keep editing"))
        alert.addButton(withTitle: quitting ? tr("仍然退出", "Quit Anyway")
            : previewOnly ? tr("放弃读数", "Discard Reading") : tr("放弃更改", "Discard changes")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    static var pauseRisk: String {
        tr("自动校准关闭未保存，重启后可能恢复。", "Turning off automatic adjustments wasn't saved. They may resume after restart.")
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if access.busy || access.confirming || editing || closing {
            showBusyHint()
            return false
        }
        return !(access.dirty || access.preview) || confirmDiscard()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window else { return }
        preferences.bridge.hint = nil
        preferences.bridge.feedback = nil
        preferences.closeEditor()
        // System sheets and list alerts can exist without an EditorSession.
        preferences.bridge.confirming = false
        provider = nil
        window.contentViewController = nil
        let ticket = lifecycle.close()
        Task { @MainActor [weak self] in
            guard let self, lifecycle.shouldHide(ticket), !closing else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func apply(_ updated: Snapshot, sample: Sample? = nil) {
        guard updated.revision >= revision else { return }
        revision = updated.revision
        state = updated.state
        preferences.editVersions = updated.editVersions
        automatic?.sync(state, sample: sample, versions: updated.editVersions)
        if !state.options.cliWrite { tickets = CalibrationTickets() }
        if let sample {
            if var check = provider, check.progress != nil {
                do {
                    try check.progress?.observe(sample, plans: state.ledger.plans)
                    provider = check
                } catch { provider = nil }
            }
            unresolved = sample.unknown
            lastSuccess = sample.date
            problem = nil
            failures = 0
            if preferences.nodes != sample.nodes { preferences.nodes = sample.nodes }
        }
        let plans = state.ledger.plans
        let mapping = Ownership(plans: plans, nodes: preferences.nodes)
        conflicts = mapping.conflictedPlans
        unmatched = Set(plans.map(\.id)).subtracting(mapping.owners.values).subtracting(conflicts)
        owners = Set(mapping.owners.keys)
        warning = lastSuccess == nil ? nil : Self.mappingWarning(plans, mapping, unknown: unresolved)
        if preferences.plans != plans { preferences.plans = plans }
        if preferences.options != state.options { preferences.options = state.options }
        resets.update(edges: Set(state.ledger.accounts.values.map(\.cycle.end)))
        if plans.isEmpty {
            watcher?.cancel()
            nextTick?.cancel()
            request?.cancel()
            rate = RefreshRate()
            degraded = false
            lastRun = .distantPast
            lastSuccess = nil
            problem = nil
            preferences.nodes = []
            failures = 0
        } else {
            emptyConnection = nil
            startWatcher()
        }
        redraw()
        for notice in updated.notices { notify(notice) }
    }

    static func mappingWarning(_ plans: [Plan], _ mapping: Ownership, unknown: Int) -> String? {
        // Unselected proxies are normal. Highlight only problems affecting a configured plan.
        guard !plans.isEmpty else { return nil }
        var messages: [String] = []
        if !mapping.conflicts.isEmpty {
            let names = plans.filter { mapping.conflictedPlans.contains($0.id) }.map(\.name)
            messages.append(([tr("节点归属冲突", "Overlapping plans")] + names).joined(separator: " · "))
        }
        let active = Set(mapping.owners.values)
        let missing = plans.filter { !active.contains($0.id) && !mapping.conflictedPlans.contains($0.id) }.map(\.name)
        if !missing.isEmpty {
            messages.append(([tr("未匹配到节点", "No matching proxies")] + missing).joined(separator: " · "))
        }
        if !messages.isEmpty { return messages.joined(separator: "\n") }
        return unknown > 0 ? tr("有无法识别的节点，已排除", "Unrecognized nodes excluded") : nil
    }

    func refresh(onDemand: Bool = false) {
        let catalogOnly = state.ledger.plans.isEmpty
        guard (!catalogOnly || onDemand), request == nil, let journal, !closing, !editing, !suspended else { return }
        nextTick?.cancel()
        let expected = revision
        let started = Date()
        refreshing = true
        request = Task {
            var recordedAt: Date?
            defer {
                refreshing = false
                request = nil
                if !catalogOnly { lastRun = Date() }
                if let recordedAt { resets.finished(sampled: recordedAt, at: lastRun) }
                schedule()
            }
            do {
                let sample = try await client.sample(forceMapping: catalogOnly)
                try Task.checkCancellation()
                if catalogOnly {
                    preferences.nodes = sample.nodes
                    emptyConnection = sample.nodes.isEmpty
                        ? tr("已连接本机 Surge，未找到节点", "Connected to Surge. No proxies found.")
                        : tr("已读取本机节点", "Local proxies loaded")
                    problem = nil
                    failures = 0
                    redraw()
                    return
                }
                let boundary = resets.boundary(started: started, sampled: sample.date)
                guard let snapshot = try await journal.record(sample, revision: expected, boundary: boundary) else { return }
                apply(snapshot, sample: sample)
                recordedAt = sample.date
                automatic.didSample()
                if degraded, let speeds = try? await client.speeds(), !Task.isCancelled {
                    updateRate(speeds)
                }
            } catch {
                if !Task.isCancelled, revision == expected {
                    automatic.suspend()
                    resets.failed()
                    failures = min(6, failures + 1)
                    problem = Self.message(error)
                    if catalogOnly { emptyConnection = problem }
                    redraw()
                }
            }
        }
    }

    private func schedule() {
        nextTick?.cancel()
        guard !state.ledger.plans.isEmpty, !closing, !suspended, request == nil, !editing else { return }
        let now = Date()
        var delay = popover.isShown && rate.interval == 5 ? 1 : rate.interval
        if failures > 0 { delay = min(60, 2 << failures) }
        let normal = max(0.1, Double(delay) - now.timeIntervalSince(lastRun))
        let wait = resets.delay(at: now, normal: normal, retrying: failures > 0)
        nextTick = Task {
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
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

    private func checkEmptyInstallation(requireRunning: Bool = true) {
        guard state.ledger.plans.isEmpty else { return }
        problem = nil
        do {
            try client.checkInstallation(requireRunning: requireRunning)
            emptyConnection = tr("已找到 Surge Mac", "Found Surge Mac")
        } catch { emptyConnection = Self.message(error) }
        redraw()
    }

    private func scan(_ operation: () async throws -> (rows: [ImportCandidate], nodes: [Node])) async throws -> [ImportCandidate] {
        do {
            let result = try await operation()
            try Task.checkCancellation()
            preferences.nodes = result.nodes
            if state.ledger.plans.isEmpty {
                problem = nil
                emptyConnection = result.rows.isEmpty
                    ? tr("已连接本机 Surge，未找到可独立导入的订阅", "Connected to Surge. No separate subscriptions found.")
                    : tr("已连接本机 Surge", "Connected to Surge")
                redraw()
            }
            return result.rows
        } catch {
            if !Task.isCancelled, state.ledger.plans.isEmpty, error is SurgeError {
                problem = nil
                emptyConnection = Self.message(error)
                redraw()
            }
            throw error
        }
    }

    private func configurePreferences() {
        preferences.onInteraction = { [weak self] in self?.automatic.interrupt() }
        preferences.bridge.onAutomatic = { [weak self] id, stamp, enabled in
            guard let self else { throw CancellationError() }
            do { try await self.setAutomatic(id, stamp: stamp, enabled: enabled) }
            catch let error as UserError { throw error }
            catch LedgerError.staleEdit { throw Self.stalePlan }
            catch is ImportError { throw Self.changedSource }
            catch let diagnostic as SurgeError { throw UserError(Self.message(diagnostic)) }
            catch { throw UserError(Self.message(error)) }
        }
        preferences.diagnostic = { $0 is SurgeError ? Self.message($0) : nil }
        preferences.onCheckInstallation = { [weak self] in self?.checkEmptyInstallation() }
        preferences.onDiscover = { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.scan { try await self.client.discover() }
        }
        preferences.onReadUsage = { [weak self] ids in
            guard let self else { throw CancellationError() }
            await self.automatic.wait()
            try Task.checkCancellation()
            return try await self.client.readUsage(ids)
        }
        preferences.onReadLink = { [weak self] text in
            guard let self else { throw CancellationError() }
            await self.automatic.wait()
            try Task.checkCancellation()
            return try await self.scan { try await self.client.readLink(text) }
        }
        preferences.onImport = { [weak self] selections in
            guard let self else { throw CancellationError() }
            let started = Date()
            try await self.perform {
                let sample = try await self.client.prepareImport(selections)
                guard selections.allSatisfy({
                    $0.used == nil || Cycle(plan: $0.plan, at: started) == Cycle(plan: $0.plan, at: sample.date)
                }) else { throw ImportError.changedSource }
                try Task.checkCancellation()
                return .addPlans(selections, sample)
            }
        }
        preferences.onSave = { [weak self] plan, used, stamp, allowTruncation in
            guard let self else { throw CancellationError() }
            let started = Date()
            let destination: FeedbackTarget? = used == nil ? nil :
                (self.preferences.quick == plan.id ? .panel(self.panelSession) : .settings)
            try await self.perform(stamp: stamp, allowTruncation: allowTruncation, feedback: destination) {
                let prior = self.state.ledger.plans.first { $0.id == plan.id }
                let rebind = prior.map {
                    $0.nodeIDs != plan.nodeIDs || $0.groupIDs != plan.groupIDs || $0.prefixes != plan.prefixes
                } ?? false
                let changedQuota = prior.map { $0.quota != plan.quota } == true
                    && self.state.ledger.accounts[plan.id]?.calibrated == true
                let sample: Sample?
                if used != nil || rebind || changedQuota {
                    sample = try await self.client.sample(forceMapping: true)
                } else if prior == nil && !self.state.ledger.plans.isEmpty {
                    sample = try? await self.client.sample(forceMapping: true)
                } else { sample = nil }
                if used != nil, let sample, Cycle(plan: plan, at: started) != Cycle(plan: plan, at: sample.date) {
                    throw LedgerError.staleEdit
                }
                return .save(plan, used, sample)
            }
        }
        preferences.onRemove = { [weak self] id in try await self?.perform { .delete(id) } }
        preferences.onOrder = { [weak self] ids in try await self?.perform { .order(ids) } }
        preferences.bridge.onPin = { [weak self] id, value in
            guard let self else { throw CancellationError() }
            try await self.perform { .setPinned(id, value) }
        }
        preferences.onClearAppearances = { [weak self] in
            guard let self else { throw CancellationError() }
            try await self.perform { .clearAppearances }
        }
        preferences.onOptions = { [weak self] options in
            guard let self else { return }
            try await self.setOptions(options)
        }
        preferences.onRetry = { [weak self] in self?.refresh(onDemand: true) }
    }

    private enum FeedbackTarget { case panel(UUID), settings }

    private func showFeedback(_ feedback: CalibrationFeedback, in target: FeedbackTarget) {
        switch target {
        case .panel(let session):
            guard panelSession == session && popover.isShown else { return }
            panelFeedback = feedback
        case .settings:
            guard preferences.isEditing else { return }
            preferences.bridge.feedback = feedback
        }
        feedbackTask?.cancel()
        feedbackTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.panelFeedback = nil
            self?.preferences.bridge.feedback = nil
        }
    }

    /// Only the local journal transaction is exclusive. Finish a racing regular
    /// sample first, then build the edit on the main actor using its latest bytes.
    func commitAutomatic(stamp: EditStamp, build: () throws -> AutomaticReading) async throws -> AdjustmentRules.Action {
        guard canAutomate, let journal else { throw CancellationError() }
        await request?.value
        try Task.checkCancellation()
        guard canAutomate else { throw CancellationError() }
        let reading = try build()
        editing = true
        nextTick?.cancel()
        defer { editing = false; schedule() }
        let updated = try await journal.edit(.automatic(reading), now: Date(), stamp: stamp)
        apply(updated)
        guard let action = updated.action else { throw LedgerError.staleEdit }
        return action
    }

    func confirmAutomatic(_ review: AutomaticReview) async throws {
        try await perform(stamp: review.stamp, feedback: .panel(panelSession)) {
            let sample = try await client.prepareCalibration(review.source, plans: state.ledger.plans)
            let latestUpdate = try await automatic.updateTime(for: review.grant.resource)
            guard !preferences.isEditing, preferences.quick == nil, !preferences.bridge.busy else {
                throw UserError(tr("请稍后重试", "Please try again shortly"), code: .busy)
            }
            guard let latest = automatic.reviews[review.id], latest.update == review.update,
                  latestUpdate == review.update, latest.valid(at: Date()),
                  problem == nil,
                  let plan = state.ledger.plans.first(where: { $0.id == review.id }),
                  state.ledger.accounts[plan.id]?.grant == review.grant,
                  state.ledger.accounts[plan.id]?.uncertain == false,
                  !conflicts.contains(plan.id), !missing.contains(plan.id),
                  !preferences.bridge.paused.contains(plan.id),
                  var progress = latest.progress else { throw LedgerError.staleEdit }
            try progress.observe(sample, plans: state.ledger.plans)
            return .save(plan, progress.used, sample)
        }
    }

    private func perform(stamp: EditStamp? = nil, allowTruncation: Bool = false,
                         feedback: FeedbackTarget? = nil, staleError: UserError? = nil,
                         _ build: () async throws -> Edit) async throws {
        guard !editing, !closing, !suspended, let journal else {
            throw UserError(tr("请稍后重试", "Please try again shortly"), code: .busy)
        }
        automatic?.interrupt()
        editing = true
        nextTick?.cancel()
        defer { editing = false; schedule() }
        do {
            await request?.value
            try Task.checkCancellation()
            let started = Date()
            let change = try await build()
            guard !closing, !suspended else { throw CancellationError() }
            let sample: Sample?
            switch change {
            case .save(_, _, let reading): sample = reading
            case .addPlans(_, let reading): sample = reading
            default: sample = nil
            }
            let boundary = sample.flatMap { resets.boundary(started: started, sampled: $0.date) }
            let updated = try await journal.edit(change, now: Date(), stamp: stamp,
                                                 boundary: boundary, allowTruncation: allowTruncation)
            if sample != nil { lastRun = Date() }
            apply(updated, sample: sample)
            if let feedback, let result = updated.calibration { showFeedback(result, in: feedback) }
            if let sample { resets.finished(sampled: sample.date, at: Date()) }
        } catch let error as UserError {
            throw error
        } catch let LedgerError.truncation(used) {
            lastRun = .distantPast
            throw AllowanceConflict(used: used)
        } catch LedgerError.staleEdit {
            throw staleError ?? UserError(tr("套餐或周期已变化，请重新打开。", "The plan or cycle changed. Reopen the editor."), code: .stale)
        } catch let error as AgentFailure {
            throw error
        } catch let error as ImportError {
            throw error
        } catch {
            throw UserError(Self.message(error))
        }
    }

    private func setOptions(_ next: Options) async throws {
        defer { updateSystemStatus() }
        do {
            try await SystemOptions.shared.apply(next, from: state.options) {
                try await perform {
                    // Merge the current permission even if a system prompt delayed this save.
                    var desired = next
                    desired.checkUpdates = state.options.checkUpdates
                    return .options(desired)
                }
            }
        } catch let error as UserError {
            throw error
        } catch {
            throw UserError(Self.message(error))
        }
    }

    private func updateSystemStatus() {
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else { return }
        preferences.loginStatus = SystemOptions.loginDescription(SMAppService.mainApp.status, requested: state.options.login)
        Task {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            preferences.notificationStatus = SystemOptions.notificationDescription(status, requested: state.options.reminders.enabled)
        }
    }

    private func notify(_ notice: Notice) {
        guard state.options.reminders.enabled, Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil,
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
            case .notFound: return tr("未找到 Surge Mac。请先安装并打开。", "Surge Mac wasn’t found. Install and open it.")
            case .multiple: return tr("找到多个 Surge 副本。请只打开要使用的版本，再重新检查。", "Multiple copies found. Open only the desired copy and check again.")
            case .old(let v): return tr("当前为 \(v)。从 Surge 导入需要 6.11.0 或更高版本。", "You have \(v). Import requires Surge Mac 6.11.0 or later.")
            case .missing: return tr("未找到 Surge 自带的命令行工具。请更新或重新安装官方版本。", "The bundled CLI is missing. Update or reinstall Surge Mac.")
            case .stopped: return tr("Surge 尚未运行。请打开后重试。", "Surge isn’t running. Open it and try again.")
            case .command: return tr("Surge 未能完成此操作。请核对版本和运行状态后重试。", "Command failed. Check the Surge version and running status.")
            case .offline: return tr("无法连接 Surge。请确认 Surge 已启动，然后重试。", "Can’t connect to Surge. Make sure it has started, then try again.")
            case .unavailable: return tr("无法运行 Surge 自带的命令行工具。请检查安装是否完整。", "The bundled Surge CLI can’t run. Check your installation.")
            case .timeout: return tr("Surge 响应超时，请稍后重试。", "Surge timed out. Try again later.")
            case .incompatible: return tr("无法识别返回内容，请检查 Surge 版本。", "Unrecognized response. Check your Surge version.")
            }
        }
        if error is StorageError { return tr("无法保存，请检查磁盘和目录权限", "Cannot save. Check disk space and permissions.") }
        if error is LedgerError { return tr("统计或设置无效，已保留上次记录", "Invalid reading or settings. Previous data retained.") }
        return tr("操作未完成，请检查系统设置后重试", "Check System Settings and try again")
    }
}

extension Controller {
    private static var stalePlan: UserError {
        UserError(tr("套餐或周期已变化，请重新核对。", "Plan or cycle changed. Check again."), code: .stale)
    }

    private static var changedSource: UserError {
        UserError(tr("订阅来源已变化，请重新核对。", "Subscription source changed. Check again."), code: .stale)
    }

    private func eligiblePlan(_ id: UUID, _ stamp: EditStamp) throws -> Plan {
        guard !suspended, !closing, let plan = state.ledger.plans.first(where: { $0.id == id }),
              stamp.matches(plan, version: preferences.editVersions[id, default: 0], now: Date())
        else { throw LedgerError.staleEdit }
        return plan
    }

    private func setAutomatic(_ id: UUID, stamp: EditStamp, enabled: Bool) async throws {
        let bridge = preferences.bridge
        if !enabled {
            bridge.paused.insert(id)
            automatic.revoke(id)
            do {
                try await perform { .authorize(id, nil, nil) }
                bridge.paused.remove(id)
            } catch {
                throw UserError(tr("本次运行已暂停自动校准。请在重启前重试关闭。",
                                   "Paused for this session. Retry turning this off before restarting."))
            }
            return
        }
        let plan = try eligiblePlan(id, stamp)
        guard let check = provider, check.stamp == stamp, !bridge.dirty, check.progress == nil else {
            throw Self.changedSource
        }
        let source = try await client.providerSource(for: id, plans: state.ledger.plans)
        guard source == check.source else { throw Self.changedSource }
        let baseline = try await automatic.updateTime(for: source.resource)
        try await perform(stamp: stamp, staleError: Self.stalePlan) {
            guard self.provider?.source == source, !bridge.dirty, !self.conflicts.contains(id),
                  !self.missing.contains(id), self.state.ledger.accounts[id]?.calibrated == true,
                  self.state.ledger.accounts[id]?.uncertain == false else {
                throw UserError(tr("请先核对节点归属和本期用量。", "Verify proxy matching and usage first."))
            }
            return .authorize(id, AutoGrant(resource: source.resource, groups: plan.groupIDs), baseline)
        }
        bridge.autoMessage[id] = baseline <= Cycle(plan: plan, at: Date()).start.addingTimeInterval(3600)
            ? AutomaticCoordinator.waitForCycle : nil
    }

    private func configureProvider() {
        preferences.onProviderClear = { [weak self] in self?.provider = nil }
        preferences.onProviderHost = { [weak self] id, stamp in
            guard let self else { throw CancellationError() }
            self.provider = nil
            do {
                _ = try self.eligiblePlan(id, stamp)
                let source = try await self.client.providerSource(for: id, plans: self.state.ledger.plans)
                try Task.checkCancellation()
                _ = try self.eligiblePlan(id, stamp)
                self.provider = ProviderCheck(source: source, stamp: stamp)
                return source.host
            } catch LedgerError.staleEdit {
                throw Self.stalePlan
            } catch let diagnostic as SurgeError {
                throw UserError(Self.message(diagnostic))
            } catch {
                throw UserError(tr("当前来源或节点归属无法核实，请手动校准。",
                                   "Can't verify the current source and proxies. Enter usage manually."))
            }
        }
        preferences.onProviderRead = { [weak self] id in
            guard let self, var check = self.provider else { throw CancellationError() }
            self.automatic.interrupt()
            await self.automatic.wait()
            try Task.checkCancellation()
            do {
                _ = try self.eligiblePlan(id, check.stamp)
                let reading = try await self.client.readProvider(check.source, plans: self.state.ledger.plans)
                try Task.checkCancellation()
                let plan = try self.eligiblePlan(id, check.stamp)
                guard self.provider?.stamp == check.stamp, self.lastSuccess ?? .distantPast <= reading.anchor.date
                else { throw ImportError.changedSource }
                check.progress = try UsageProgress(plan: plan, plans: self.state.ledger.plans,
                                                   used: reading.used, anchor: reading.anchor)
                check.expiresAt = reading.expiresAt
                // Compare at the same local sample, without moving the real baseline or sending reminders.
                var preview = self.state
                try preview.ledger.ingest(reading.anchor)
                let local = Meter(plan: plan, state: preview, now: reading.anchor.date).used
                self.provider = check
                return ProviderPreview(used: reading.used, overLimit: reading.overLimit,
                                       date: reading.anchor.date, localUsed: local)
            } catch ImportError.allowance {
                throw UserError(tr("总额度不一致，请核对 GB 和 GiB。", "Allowances differ. Check GB and GiB."))
            } catch ImportError.incomplete {
                throw UserError(tr("服务商未提供完整用量，可手动填写。", "Usage is incomplete. You can enter it manually."))
            } catch let suggestion as TextUsage {
                throw suggestion
            } catch let diagnostic as SurgeError {
                throw UserError(Self.message(diagnostic))
            } catch {
                throw UserError(tr("无法核实本期用量、有效期或总额度，请手动校准。",
                                   "Couldn't verify usage, expiry or allowance. Enter usage manually."))
            }
        }
        preferences.onProviderApply = { [weak self] id in
            let stale = UserError(tr("读数已失效，请重新核对或手动校准。",
                                     "Reading expired. Check again or enter usage manually."))
            guard let self, let check = self.provider else { throw stale }
            do {
                try await self.perform(stamp: check.stamp, feedback: .settings) {
                    _ = try self.eligiblePlan(id, check.stamp)
                    let sample = try await self.client.prepareCalibration(check.source, plans: self.state.ledger.plans)
                    try Task.checkCancellation()
                    guard self.provider?.stamp == check.stamp, var progress = self.provider?.progress,
                          check.expiresAt.map({ $0 > Date() }) ?? true else { throw stale }
                    try progress.observe(sample, plans: self.state.ledger.plans)
                    return .save(progress.plan, progress.used, sample)
                }
                self.provider = nil
            } catch let error as UserError { throw error }
            catch { throw stale }
        }
    }

    func handle(_ request: AgentRequest) async -> AgentResponse {
        guard !closing, !suspended, journal != nil else { return .error(.busy) }
        let now = Date()
        switch request {
        case .status:
            let keys = tickets.issue(state, versions: preferences.editVersions, now: now)
            return .status(state, now: now, tokens: keys, stale: problem != nil || lastSuccess == nil,
                           conflicts: conflicts)
        case .redacted:
            return .redacted(state, now: now, stale: problem != nil || lastSuccess == nil,
                             unreliable: conflicts.union(unmatched))
        case .calibrate(let input):
            guard state.options.cliWrite else { return .error(.writeDisabled) }
            guard access.styleAllowed else { return .error(.busy) }
            guard let plan = state.ledger.plans.first(where: { $0.id == input.id }) else { return .error(.notFound) }
            let version = preferences.editVersions[plan.id, default: 0]
            guard let stamp = tickets.lookup(input.token, plan: plan, version: version, now: now)
            else { return .error(.stale) }
            do {
                let used = try input.used(quota: plan.quota)
                try await perform(stamp: stamp) {
                    let sample = try await client.sample(forceMapping: true)
                    guard !access.keepEditor, preferences.quick == nil else { throw AgentFailure.busy }
                    guard state.options.cliWrite, tickets.lookup(input.token, plan: plan, version: version, now: Date()) != nil
                    else { throw AgentFailure.stale }
                    return .save(plan, used, sample)
                }
                return .saved
            } catch let error as AgentFailure { return .error(error) }
            catch let error as UserError { return .error(error.code) }
            catch { return .error(.failed) }
        }
    }
}

extension Controller {
    private func configureUpdates(_ checker: UpdateChecker) {
        self.checker = checker
        let bridge = preferences.bridge
        checker.onChange = { [weak checker, weak bridge] in
            guard let checker, let bridge else { return }
            if bridge.checking != checker.checking { bridge.checking = checker.checking }
            if bridge.manualVersion != checker.manualVersion { bridge.manualVersion = checker.manualVersion }
            if bridge.updateMessage != checker.message { bridge.updateMessage = checker.message }
        }
        bridge.onUpdateToggle = { [weak self] enabled in
            guard let self else { throw CancellationError() }
            try await self.setUpdateChecks(enabled)
        }
        bridge.onCheck = { [weak checker] in checker?.checkNow() }
        bridge.onViewUpdate = { [weak self] version in self?.viewUpdate(version) }
        checker.setEnabled(state.options.checkUpdates)
    }

    private func setUpdateChecks(_ enabled: Bool) async throws {
        updateGeneration += 1
        let generation = updateGeneration
        if !enabled {
            checker?.setEnabled(false)
            panelVersion = nil
        }
        do {
            try await perform {
                var options = state.options
                options.checkUpdates = enabled
                return .options(options)
            }
        } catch {
            if !enabled, generation == updateGeneration {
                preferences.bridge.updatePaused = true
            }
            throw error
        }
        guard generation == updateGeneration else { return }
        preferences.bridge.updatePaused = false
        checker?.setEnabled(enabled)
    }

    func viewUpdate(_ version: String) {
        guard state.options.checkUpdates, !preferences.bridge.updatePaused,
              let url = UpdateChecker.releaseURL(version) else { return }
        NSWorkspace.shared.open(url)
    }

    func ignoreUpdate(_ version: String) {
        checker?.ignore(version)
        panelVersion = nil
    }
}
