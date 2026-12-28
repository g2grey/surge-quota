import Foundation
import QuotaCore

/// Editable fields are intentionally separate from the link and any response body.
struct ImportDraft: Identifiable {
    let id: String
    let matched: Int
    let canFetch: Bool
    var draft: PlanDraft
    var day = 0
    var selected: Bool
    var failed = false
    var fetched = false
    var suggestion: TextUsage?
    private var fetchedAt = Date()

    // Keep the original amount visible while the user verifies the allowance and unit.
    var showsTextSuggestion: Bool {
        guard let suggestion else { return false }
        let hasUsage = suggestion.used != nil || suggestion.remaining != nil
            || (suggestion.upload != nil && suggestion.download != nil)
        return (draft.limit.isEmpty && suggestion.total != nil)
            || (draft.reading.isEmpty && hasUsage)
    }

    mutating func fillText() {
        guard let suggestion else { return }
        let factor = draft.plan.unit.bytes
        if draft.limit.isEmpty, let total = suggestion.total {
            draft.limit = Amount.text(total.bytes, factor: factor)
            if suggestion.remaining != nil { return }
        }
        if draft.reading.isEmpty, let used = suggestion.usage(quota: draft.value.quota) {
            draft.setReading(Amount.text(used, factor: factor), at: fetchedAt)
        }
    }
    var needsNodeReview: Bool { !draft.plan.nodeIDs.isEmpty }

    struct Fields: Equatable {
        let draft: PlanDraft
        let day: Int
        let selected: Bool
    }

    var fields: Fields { Fields(draft: draft, day: day, selected: selected) }

    init(_ source: ImportCandidate, at date: Date = Date()) {
        id = source.id
        matched = source.matched
        canFetch = source.canFetch
        // Only a verified subscription group can be preselected.
        selected = source.matched > 0 && source.plan.nodeIDs.isEmpty
        draft = PlanDraft(source.plan)
        if source.suggestion != nil || source.failed || source.used != nil || source.plan.quota > 0 { apply(source, at: date) }
    }

    /// Preserve corrections, including a manually entered zero. Never apply by array position.
    mutating func apply(_ source: ImportCandidate, at date: Date = Date()) {
        guard source.id == id else { return }
        suggestion = source.failed ? nil : source.suggestion
        fetchedAt = date
        failed = source.failed
        guard !failed else { return }
        fetched = true
        let unit = draft.plan.unit
        if draft.limit.isEmpty, source.plan.quota > 0 {
            draft.limit = Amount.text(source.plan.quota, factor: unit.bytes)
        }
        if draft.reading.isEmpty, let used = source.used, used >= 0 {
            let capped = source.plan.quota > 0 ? min(used, source.plan.quota) : used
            draft.setReading(Amount.text(capped, factor: unit.bytes), at: date)
        }
    }

    var exhausted: Bool {
        draft.value.quota > 0 && draft.used == draft.value.quota
    }

    var hasReset: Bool { draft.plan.fixedReset?.valid ?? (1...31).contains(day) }

    func staleReading(at now: Date = Date()) -> Bool {
        hasReset && draft.staleReading(at: now, day: draft.plan.fixedReset == nil ? day : nil)
    }

    var selection: ImportSelection? {
        guard selected, matched > 0, hasReset, draft.validationError == nil,
              !staleReading() else { return nil }
        var plan = draft.value
        if plan.fixedReset == nil { plan.day = day }
        return ImportSelection(plan: plan, used: draft.used, sourceID: id, confirmedNameMatch: needsNodeReview)
    }

    /// Manual selections take priority in normal metering. During import any overlap,
    /// including a manual override of another plan's group, requires user intervention.
    func overlaps(_ plans: [Plan], nodes: [Node]) -> Bool {
        let p = draft.plan
        guard !plans.isEmpty else { return false }
        if plans.contains(where: { other in
            !p.groupIDs.isDisjoint(with: other.groupIDs) || !p.nodeIDs.isDisjoint(with: other.nodeIDs)
        }) { return true }
        let previous = Ownership(plans: plans, nodes: nodes)
        let current = Ownership(plans: [p], nodes: nodes)
        return current.owners.keys.contains { previous.owners[$0] != nil || previous.conflicts.contains($0) }
    }

    /// Round for display only. Editing and unit conversion still use the underlying byte-accurate text.
    static func display(_ exact: String, in unit: VolumeUnit) -> String {
        guard let bytes = Amount.bytes(exact, factor: unit.bytes) else { return exact }
        let label = Amount.text(bytes, factor: unit.bytes, places: 2)
        return bytes > 0 && label == "0" ? "<0.01" : label
    }

    static func message(for error: Error) -> String {
        switch error as? ImportError {
        case .invalidLink:
            return tr("请输入有效的 HTTPS 订阅链接。", "Enter a valid HTTPS subscription URL.")
        case .mismatch:
            return tr("无法可靠匹配本机节点。请核对当前配置或手动添加。",
                      "No reliable local match. Check the active profile or add manually.")
        case .changedSource:
            return tr("订阅来源已变更，请返回并重新扫描。", "The subscription source changed. Go back and scan again.")
        case .conflict:
            return tr("节点归属有冲突，请核对已选和已有套餐。", "Overlapping proxies. Review selected and existing plans.")
        case .allowance:
            return tr("总额度不一致，请核对 GB 和 GiB。", "Allowances differ. Check GB and GiB.")
        case .incomplete:
            return tr("用量不完整，可手动填写。", "Incomplete usage. You can enter it manually.")
        case .unavailable:
            return tr("无法读取订阅，请检查链接、网络或服务商的访问限制。",
                      "Cannot read subscription. Check the link, network or provider restrictions.")
        case nil:
            return tr("操作失败，请检查 Surge 连接、节点归属和存储权限。",
                      "Check the Surge connection, proxy matches and disk access.")
        }
    }
}
