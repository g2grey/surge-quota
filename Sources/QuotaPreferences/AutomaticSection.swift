import QuotaCore
import SwiftUI

extension PlanDraft {
    func canEnableAutomatic(_ original: Plan, host: String?, calibrated: Bool) -> Bool {
        calibrated && host != nil && !hasChanges(from: original) && canCheckProvider(original)
    }
}

enum UsageHelp {
    static var units: String {
        tr("有些服务商把 GiB 标成 GB。切换单位只换算显示值，字节数不变。",
           "Some providers label GiB as GB. Switching units converts the display without changing the byte count.")
    }
    static var scope: String {
        tr("本机只统计经这台 Mac 的 Surge 转发且归入此套餐的代理流量。服务商可能还计入其他设备独立使用的流量。",
           "Local estimates include only proxy traffic routed through Surge on this Mac and matched to this plan. Your provider may count other devices too.")
    }
    static var devices: String {
        tr("采用服务商读数后，应用在此基础上累计本机用量。其他设备的用量不会实时同步。",
           "After applying a reading, the app adds local usage to it. Other devices do not sync in real time.")
    }
}

struct AutomaticSection: View {
    @ObservedObject var bridge: PreferencesBridge
    let plan: Plan
    let stamp: EditStamp?
    let host: String?
    let eligible: Bool
    let dirty: Bool
    let calibrated: Bool
    let resolving: Bool
    let previewing: Bool
    @Binding var confirming: Bool
    @State private var saving = false
    @State private var error: String?

    static func canToggle(enabled: Bool, eligible: Bool, saving: Bool) -> Bool {
        !saving && (enabled || eligible)
    }

    private var enabled: Bool { bridge.automatic.contains(plan.id) }
    private var paused: Bool { bridge.paused.contains(plan.id) }
    private var disclosure: String {
        tr("Surge 成功更新订阅后（含手动更新），应用可能额外访问该订阅一次。服务商会看到出口 IP、完整请求路径和查询参数。",
           "After a successful Surge update, including a manual one, the app may make one extra request. The provider sees your public IP, full path and query.")
    }

    private var reason: String? {
        if paused { return tr("本次运行已暂停，请在重启前重试关闭。", "Paused for this session. Retry turning off before restarting.") }
        if let error { return error }
        if enabled { return bridge.autoMessage[plan.id] }
        if stamp == nil || dirty { return tr("请先保存套餐更改，再开启。", "Save plan changes before turning this on.") }
        if !plan.nodeIDs.isEmpty { return tr("此套餐含手选节点，仍可手动校准。", "Manually selected proxies require manual calibration.") }
        if !plan.prefixes.isEmpty || plan.groupIDs.isEmpty {
            return tr("名称前缀或混合组无法核实单一来源。", "Prefixes or mixed groups prevent single-source verification.")
        }
        if !calibrated { return tr("请先校准本期用量。", "Set usage for this cycle first.") }
        if previewing {
            return tr("请先应用或放弃手动核对的读数。", "Apply or discard the manual reading first.")
        }
        if resolving { return tr("正在核对订阅，请稍候。", "Checking the subscription. Please wait.") }
        if host == nil {
            return tr("还未确认订阅主机，请先核对来源。", "Verify the subscription host before turning this on.")
        }
        return nil
    }

    var body: some View {
        Section {
            Toggle(tr("自动校准用量", "Automatically adjust usage"), isOn: Binding(
                get: { enabled && !paused },
                set: { if $0 { confirming = true } else { save(false) } }
            ))
            .disabled(paused || !Self.canToggle(enabled: enabled, eligible: eligible, saving: saving))
            .confirmationDialog(tr("允许自动核对 \(host ?? "")？", "Allow automatic checks for \(host ?? "")?"),
                                isPresented: $confirming, titleVisibility: .visible) {
                Button(tr("确认开启", "Turn on")) { save(true) }
                Button(tr("取消", "Cancel"), role: .cancel) {}
            } message: { Text(disclosure) }
            if let reason { Text(reason).foregroundStyle(.orange) }
            if paused {
                Button(tr("重试关闭", "Retry turning off")) { save(false) }.disabled(saving)
            } else if !enabled {
                Text(tr("每个套餐默认关闭。关闭时不会在后台访问订阅。", "Off by default per plan. No background subscription requests while off."))
                if let host {
                    Text(verbatim: host).fontWeight(.medium).textSelection(.enabled)
                    Text(disclosure)
                }
            }
            Text(tr("每个来源每 24 小时最多自动读取一次。只自动调高，较大差额仅在套餐旁提示。关闭立即生效，已发请求无法撤回。",
                    "At most one automatic request per source every 24 hours. Only increases are automatic. Larger differences appear beside the plan. Turning off is immediate. Sent requests cannot be recalled."))
            if enabled, reason == nil {
                Text(tr("等待 Surge 下次成功更新订阅。应用不会主动刷新订阅。",
                        "Waiting for the next successful Surge update. This app does not refresh subscriptions."))
            }
            if let date = bridge.checkedAt[plan.id] {
                LabeledContent(tr("上次核对", "Last checked"), value: date.formatted())
            }
            if let date = bridge.adjustedAt[plan.id], let delta = bridge.adjustment[plan.id] {
                LabeledContent(tr("上次自动校准", "Last automatic adjustment"), value: date.formatted())
                let amount = String(Amount.difference(delta, in: plan.unit).dropFirst())
                Text(tr("本期已用量自动增加 \(amount)。", "Usage increased by \(amount) automatically."))
            }
            DisclosureGroup(tr("使用条件", "Requirements")) {
                let rules = AdjustmentRules(quota: plan.quota)
                let limit = Amount.display(rules.limit, in: plan.unit)
                Text(tr("需要独立订阅、完整读数和一致的额度。订阅须在本期开始超过 1 小时后成功更新。每次最多自动调高总额的 1%（约 \(limit)）。超过上限或需调低时请手动核对。",
                        "Requires a dedicated subscription, complete usage and a matching allowance. Surge must update more than one hour after reset. Each increase is limited to 1% (about \(limit)). Review larger increases and all decreases manually."))
                if rules.limit <= rules.ignore {
                    Text(tr("此套餐的上限未超过忽略值，仅自动核对。", "The limit is within the ignored range. Checks only."))
                } else {
                    let threshold = Amount.text(rules.ignore, factor: 1_000_000) + " MB"
                    Text(tr("差额不超过 \(threshold) 时通常不调整。", "Differences up to \(threshold) are normally ignored."))
                }
                Text(UsageHelp.devices)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func save(_ value: Bool) {
        guard let stamp, !saving, !value || eligible else { return }
        saving = true
        bridge.busy = true
        error = nil
        Task {
            defer { saving = false; bridge.busy = false }
            do { try await bridge.onAutomatic(plan.id, stamp, value) }
            catch { self.error = error.localizedDescription }
        }
    }
}
