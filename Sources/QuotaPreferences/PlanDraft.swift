import Foundation
import QuotaCore

struct PlanDraft: Equatable {
    var plan: Plan
    var limit: String
    var prefixes: String
    private var input = ""
    private var readingStarted: Date?
    private var inputCycle: Cycle?
    var readingCycleChanged: Bool {
        guard let readingStarted, plan.fixedReset?.valid != false else { return false }
        return inputCycle != Cycle(plan: plan, at: readingStarted)
    }
    var reading: String {
        get { input }
        set { setReading(newValue, at: Date()) }
    }
    private(set) var remaining = false

    init(_ plan: Plan) {
        self.plan = plan
        limit = plan.quota > 0 ? Amount.text(plan.quota, factor: plan.unit.bytes) : ""
        prefixes = plan.prefixes.joined(separator: ", ")
    }

    // The input mode alone is not saved and does not count as an edit.
    func hasChanges(from original: Plan) -> Bool {
        let start = PlanDraft(original)
        return plan != original || limit != start.limit || prefixes != start.prefixes || !reading.isEmpty
    }

    /// A format or unit change must not make an old reading look current.
    mutating func setReading(_ value: String, at date: Date) {
        if input.isEmpty {
            readingStarted = date
            inputCycle = plan.fixedReset?.valid == false ? nil : Cycle(plan: plan, at: date)
        }
        if value.isEmpty { readingStarted = nil; inputCycle = nil }
        input = value
    }

    func staleReading(at now: Date = Date(), day: Int? = nil) -> Bool {
        guard let readingStarted, plan.fixedReset?.valid != false else { return false }
        var schedule = plan
        if let day { schedule.day = day }
        return Cycle(plan: schedule, at: readingStarted) != Cycle(plan: schedule, at: now)
    }

    static var staleMessage: String {
        tr("已跨过重置时间，请清空用量后重新填写或返回重新读取。",
           "A new cycle started. Clear and re-enter usage or go back and fetch it again.")
    }

    var value: Plan {
        var result = plan
        result.name = plan.name.trimmingCharacters(in: .whitespacesAndNewlines)
        result.shortName = plan.shortName.trimmingCharacters(in: .whitespacesAndNewlines)
        result.quota = Amount.bytes(limit, factor: plan.unit.bytes) ?? 0
        var unique = Set<String>()
        result.prefixes = prefixes.components(separatedBy: CharacterSet(charactersIn: ",，;；\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && unique.insert($0).inserted }
        return result
    }

    var used: Int64? {
        guard let entry = Amount.bytes(reading, factor: plan.unit.bytes), entry <= value.quota else { return nil }
        return remaining ? value.quota - entry : entry
    }

    func allowanceWarning(previous: Int64?, changedCycle: Bool) -> String? {
        guard !changedCycle, let previous, value.quota < previous else { return nil }
        if let used {
            let amount = Amount.display(used, in: plan.unit)
            return tr("新额度低于本期已用量。保存后将用新读数 \(amount) 覆盖本期已用量，调高额度也无法恢复原值。",
                      "The new allowance is below current usage. Saving replaces this cycle’s usage with \(amount). Raising the allowance cannot restore the previous value.")
        }
        return tr("新额度低于本期已用量，超出部分将被截断。再次调高额度无法恢复原值。",
                  "This allowance is below current usage. Any excess will be permanently discarded.")
    }

    var basicsError: String? {
        var draft = self
        draft.reading = ""
        draft.prefixes = ""
        return draft.validationError
    }

    var validationError: String? {
        let result = value
        guard !result.name.isEmpty else { return tr("请填写套餐名称", "Enter a plan name") }
        if ([result.name, result.shortName] + result.prefixes).contains(where: { $0.contains("://") }) {
            return tr("请仅输入名称或前缀，不要粘贴链接", "Enter a name or prefix without a URL")
        }
        guard result.quota > 0 else { return tr("请输入大于零的总额度", "Enter a positive allowance") }
        guard result.fixedReset?.valid != false else {
            return tr("请设置 1～365 天的周期及已知重置日期", "Choose 1–365 days and a known reset date")
        }
        guard reading.isEmpty || used != nil else {
            return tr("用量须为 0 到总额之间的数字", "Enter an amount between zero and your allowance")
        }
        return nil
    }

    mutating func setUnit(_ new: VolumeUnit) {
        guard new != plan.unit else { return }
        if let bytes = Amount.bytes(limit, factor: plan.unit.bytes) {
            limit = Amount.text(bytes, factor: new.bytes)
        }
        if let bytes = Amount.bytes(reading, factor: plan.unit.bytes) {
            reading = Amount.text(bytes, factor: new.bytes)
        }
        plan.unit = new
    }

    mutating func setRemaining(_ flag: Bool) {
        guard flag != remaining else { return }
        if let current = used {
            reading = Amount.text(flag ? value.quota - current : current, factor: plan.unit.bytes)
        }
        remaining = flag
    }
}

struct MatchPreview {
    let matched: Set<String>
    let duplicates: Set<String>
    let conflicts: Set<String>
    let unmatched: Set<String>
    let elsewhere: Set<String>
    let reassigned: Set<String>

    init(plan: Plan, others: [Plan], nodes: [Node]) {
        let result = Ownership(plans: others.filter { $0.id != plan.id } + [plan], nodes: nodes)
        matched = Set(result.owners.compactMap { $0.value == plan.id ? $0.key : nil })
        // Ownership covers all plans. Manual selections take precedence over group matches.
        let manual = Set(others.filter { $0.id != plan.id }.flatMap(\.nodeIDs))
        var relevant = Set<String>()
        unmatched = result.unmatched
        let priorManual = others.first { $0.id == plan.id }?.nodeIDs ?? []
        let newManual = plan.nodeIDs.subtracting(priorManual)
        if newManual.isEmpty {
            reassigned = []
        } else {
            let previous = Ownership(plans: others, nodes: nodes)
            reassigned = newManual.filter { id in
                guard let owner = previous.owners[id] else { return false }
                return owner != plan.id && result.owners[id] == plan.id
            }
        }
        var overlap = Set<String>()
        var elsewhere = Set<String>()
        for node in nodes {
            let count = node.groups.keys.filter { plan.groupIDs.contains($0) }.count
                + plan.prefixes.filter { node.name.hasPrefix($0) }.count
                + (plan.nodeIDs.contains(node.id) ? 1 : 0)
            if result.conflicts.contains(node.id),
               plan.nodeIDs.contains(node.id) || (count > 0 && !manual.contains(node.id)) {
                relevant.insert(node.id)
            }
            if count > 1 { overlap.insert(node.id) }
            if count > 0, let owner = result.owners[node.id], owner != plan.id {
                elsewhere.insert(node.id)
            }
        }
        conflicts = relevant
        self.elsewhere = elsewhere
        duplicates = overlap
    }
}
