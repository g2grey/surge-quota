import QuotaCore
import SwiftUI

extension PlanDraft {
    func canEnableAutomatic(_ original: Plan, host: String?, calibrated: Bool) -> Bool {
        calibrated && host != nil && !hasChanges(from: original) && canCheckProvider(original)
    }
}

struct AutomaticRequirements {
    let increase: String
    let review: String

    init(plan: Plan) {
        let rules = AdjustmentRules(quota: plan.quota)
        guard rules.limit > rules.ignore else {
            increase = tr("此套餐只自动核对，不自动调整用量。", "This plan is checked automatically. Usage changes require confirmation.")
            review = tr("有需确认的差额时，在面板核对。", "Review any flagged differences in the panel.")
            return
        }
        let threshold = Amount.text(rules.ignore, factor: 1_000_000) + " MB"
        let amount = Amount.adjustmentMagnitude(rules.limit.magnitude, in: plan.unit)
        let limit = amount.exact ? amount.text : tr("约 ", "about ") + amount.text
        increase = tr("差额不超过 \(threshold) 时通常不调整。每次最多调高总额的 1%（\(limit)）。",
                      "Differences up to \(threshold) are usually ignored. Increases are limited to 1% of the allowance (\(limit)) per check.")
        review = tr("超过上限、需调低用量或仅一方显示已耗尽时，在面板确认。",
                    "Confirm larger increases, decreases or a zero balance on only one side in the panel.")
    }
}

struct AutomaticSection: View {
    @ObservedObject var model: PreferencesModel
    @ObservedObject var bridge: PreferencesBridge
    let plan: Plan
    let back: () -> Void
    @StateObject private var setup = AutomaticSetup()

    static func canToggle(enabled: Bool, eligible: Bool, saving: Bool) -> Bool {
        !saving && (enabled || eligible)
    }

    private var enabled: Bool { bridge.automatic.contains(plan.id) }
    private var paused: Bool { bridge.paused.contains(plan.id) }
    private var disclosure: String {
        tr("Surge 手动或定时更新订阅成功后，应用可能额外请求一次。服务商可见出口 IP、完整请求路径和查询参数。",
           "After a manual or scheduled subscription update in Surge succeeds, the app may make one extra request. The provider sees your public IP, full request path and query.")
    }

    var reason: String? {
        if paused { return StopAutomatic.pauseNotice }
        if enabled { return bridge.autoMessage[plan.id] }
        if !plan.nodeIDs.isEmpty { return tr("含手选节点，请手动校准。", "This plan includes manually selected proxies. Adjust usage manually.") }
        if !plan.prefixes.isEmpty || plan.groupIDs.isEmpty {
            return tr("无法核实单一订阅来源，请手动校准。", "A single subscription source can’t be verified. Adjust usage manually.")
        }
        if model.usage[plan.id] == nil || bridge.notices[plan.id] != nil {
            return tr("请先核对归属并校准本期用量。", "Check matching and adjust usage first.")
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                BackButton(title: tr("返回套餐详情", "Back to Details"), action: leave)
                Spacer()
                Text(plan.name).font(.headline).lineLimit(1).help(plan.name)
            }.padding()
            Divider()
            Form {
                Section(tr("自动校准", "Automatic Adjustments")) {
                    status
                    if let date = bridge.checkedAt[plan.id] {
                        LabeledContent(tr("上次核对", "Last checked"), value: date.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let date = bridge.adjustedAt[plan.id], let delta = bridge.adjustment[plan.id] {
                        let amount = Amount.difference(delta, in: plan.unit)
                        LabeledContent(tr("上次自动校准", "Last automatic adjustment"),
                                       value: date.formatted(date: .abbreviated, time: .shortened) + "   " + amount)
                    }
                }
                Section(tr("使用条件", "How it works")) { requirements }
            }.formStyle(.grouped)
        }
        .disabled(bridge.busy || model.quick != nil)
        .onExitCommand(perform: leave)
        .alert(tr("允许自动核对 \(setup.host ?? "")？", "Allow automatic checks for \(setup.host ?? "")?"),
               isPresented: $setup.confirm) {
            Button(tr("取消", "Cancel"), role: .cancel) { setup.release(model) }.keyboardShortcut(.defaultAction)
            Button(tr("确认开启", "Enable")) { setup.enable(model, id: plan.id) }
        } message: { Text(disclosure) }
    }

    @ViewBuilder
    private var status: some View {
        if enabled {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(paused ? tr("本次已暂停", "Paused for this session") : tr("已开启", "On"))
                    if let reason {
                        Text(reason).foregroundStyle(.orange)
                    } else {
                        Text(tr("等待 Surge 下次成功更新订阅", "Waiting for the next successful subscription update in Surge"))
                            .foregroundStyle(.secondary)
                    }
                }.fixedSize(horizontal: false, vertical: true)
                Spacer()
                StopAutomatic(model: model, bridge: bridge, plan: plan, managing: true).fixedSize()
            }
        } else if setup.session != nil {
            HStack {
                ProgressView().controlSize(.small)
                Text(tr("正在本机核对来源…", "Checking the source locally…"))
                Spacer()
                Button(tr("停止", "Stop")) { setup.release(model) }
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(tr("未开启", "Off"))
                    Spacer()
                    Button(tr("开启自动校准…", "Enable Automatic Adjustments…")) { setup.begin(model, id: plan.id) }
                        .disabled(!Self.canToggle(enabled: enabled, eligible: reason == nil, saving: bridge.busy))
                }
                if let reason {
                    Text(reason).foregroundStyle(.orange)
                } else {
                    if let error = setup.error { Text(error).foregroundStyle(.orange) }
                    Text(disclosure).foregroundStyle(.secondary)
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var requirements: some View {
        let rules = AutomaticRequirements(plan: plan)
        return VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
                rule(tr("订阅要求", "Source"),
                     tr("独立订阅，读数完整，总额度与本机一致。", "A dedicated subscription with complete readings and a matching allowance."))
                rule(tr("何时核对", "Timing"),
                     tr("仅核对开启后成功更新的订阅。更新时间须晚于上次校准，且距本期开始超过 1 小时。",
                        "Only updates after enabling count. They must succeed after the last adjustment and more than an hour into this cycle."))
                rule(tr("请求频率", "Frequency"),
                     tr("每个来源 24 小时内最多自动请求一次，失败也计入。", "One automatic request per source in any 24 hours, including failed attempts."))
                rule(tr("自动调高", "Increases"), rules.increase)
                rule(tr("手动确认", "Review"), rules.review)
            }
            Divider()
            Text(tr("应用不会主动刷新订阅。校准后只继续累计这台 Mac 转发的流量，其他设备的用量不会实时同步。",
                    "The app never refreshes subscriptions. After an adjustment, only traffic routed through this Mac is added. Other devices don’t sync in real time."))
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func rule(_ label: String, _ detail: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary).fixedSize()
            Text(detail).fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }

    private func leave() {
        guard !bridge.busy, !bridge.confirming else { return }
        setup.release(model)
        back()
    }
}

/// Only the explicit enable flow owns an editor. Browsing the status page stays read-only.
@MainActor
final class AutomaticSetup: ObservableObject {
    @Published private(set) var session: EditorSession?
    @Published private(set) var error: String?
    @Published var confirm = false
    private(set) var host: String?
    private var stamp: EditStamp?

    func release(_ model: PreferencesModel) {
        if let session { model.closeEditor(session) }
        session = nil
        host = nil
        stamp = nil
        confirm = false
    }

    @discardableResult
    func begin(_ model: PreferencesModel, id: UUID) -> Task<Void, Never>? {
        guard let current = model.plans.first(where: { $0.id == id }),
              let active = model.openEditor() else { return nil }
        let latest = model.stamp(current)
        session = active
        error = nil
        let task = Task { @MainActor in
            do {
                try Task.checkCancellation()
                let source = try await model.onProviderHost(current.id, latest)
                try Task.checkCancellation()
                guard model.editor === active else { return }
                guard let refreshed = model.plans.first(where: { $0.id == current.id }),
                      latest.matches(refreshed, version: model.editVersions[current.id, default: 0], now: Date()),
                      model.bridge.notices[current.id] == nil,
                      PlanDraft(refreshed).canEnableAutomatic(current, host: source, calibrated: model.usage[current.id] != nil) else {
                    error = tr("套餐或周期已变化，请重新核对。", "Plan or cycle changed. Check again.")
                    release(model)
                    return
                }
                host = source
                stamp = latest
                model.report(active, confirming: true)
                confirm = true
            } catch {
                guard model.editor === active else { return }
                if !Task.isCancelled { self.error = error.localizedDescription }
                release(model)
            }
        }
        active.cancelProvider = { [weak model] in
            task.cancel()
            model?.onProviderClear()
            return task
        }
        return task
    }

    @discardableResult
    func enable(_ model: PreferencesModel, id: UUID) -> Task<Void, Never>? {
        guard let session, let stamp, model.editor === session, !model.bridge.busy else { return nil }
        model.report(session, busy: true, confirming: false)
        return Task {
            do { try await model.bridge.onAutomatic(id, stamp, true) }
            catch { self.error = error.localizedDescription }
            release(model)
        }
    }
}

struct StopAutomatic: View {
    @ObservedObject var model: PreferencesModel
    @ObservedObject var bridge: PreferencesBridge
    let plan: Plan
    var reading = false
    var managing = false
    @State private var showing = false

    var body: some View {
        if bridge.automatic.contains(plan.id) {
            Group {
                if bridge.paused.contains(plan.id) {
                    Button(managing ? tr("重试关闭", "Retry Turning Off") : tr("暂停 · 重试关闭", "Paused · Retry")) { revoke() }
                        .foregroundStyle(.orange)
                } else {
                    Button(managing ? tr("关闭自动校准…", "Turn Off…") : tr("自动校准 · 已开启 ▾", "Auto-Adjust · On ▾")) { showing = true }
                        .popover(isPresented: $showing) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(plan.name).font(.headline)
                                Text(tr("仅停止此套餐的自动核对。取消编辑不会恢复。已发出的请求无法撤回。",
                                        "Only automatic checks for this plan stop. Cancelling edits won't re-enable them. Sent requests cannot be recalled."))
                                Button(tr("立即关闭自动校准", "Turn Off Now")) { revoke() }
                            }.padding().frame(width: 310)
                        }
                }
            }
            .disabled(reading || bridge.busy || bridge.confirming)
            .help(reading ? Self.stopFirst : bridge.paused.contains(plan.id)
                  ? Self.warning : tr("管理自动校准", "Manage automatic checks"))
        }
    }

    static var stopFirst: String {
        tr("停止读取后可关闭自动校准", "Stop reading before turning off automatic checks.")
    }

    static var warning: String {
        tr("关闭未保存，重启后可能恢复。请重试关闭。", "Couldn’t save this change. Retry before restarting or automatic checks may resume.")
    }

    static var pauseNotice: String {
        tr("关闭未保存，重启后可能恢复。", "Couldn’t save this change. Automatic checks may resume after restarting.")
    }

    @discardableResult
    func revoke() -> Task<Void, Never>? {
        guard !bridge.busy, !bridge.confirming, !reading, bridge.automatic.contains(plan.id) else { return nil }
        showing = false
        // The owner pauses the plan before attempting to persist the change.
        let retrying = bridge.paused.contains(plan.id)
        bridge.busy = true
        return Task {
            defer { bridge.busy = false }
            do {
                try await bridge.onAutomatic(plan.id, model.stamp(plan), false)
                bridge.hint = tr("自动校准已关闭", "Automatic adjustments off")
            } catch {
                if !model.isEditing && !managing {
                    bridge.hint = Self.warning
                } else if retrying {
                    bridge.hint = tr("重试失败，请稍后再试。", "Couldn’t save the change. Try again later.")
                }
            }
        }
    }
}
