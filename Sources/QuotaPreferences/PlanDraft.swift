import Foundation
import QuotaCore

/// Keep text editing separate from the ledger. Ten decimal places resolve one
/// byte in both units, even after toggling units several times.
enum Amount {
    static func bytes(_ input: String, factor: Int64) -> Int64? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 28,
              text.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
              text.contains(where: \.isNumber), text.filter({ $0 == "." }).count <= 1,
              let decimal = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var product = decimal * Decimal(factor)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &product, 0, .plain)
        guard rounded >= 0, rounded <= Decimal(Int64.max),
              rounded != 0 || decimal == 0 else { return nil }
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    static func text(_ bytes: Int64, factor: Int64, places: Int = 10) -> String {
        var amount = Decimal(bytes) / Decimal(factor)
        var result = Decimal()
        NSDecimalRound(&result, &amount, places, .plain)
        return NSDecimalNumber(decimal: result).stringValue
    }

    static func display(_ bytes: Int64, in unit: VolumeUnit) -> String {
        let number = text(bytes, factor: unit.bytes, places: 2)
        return "\(bytes > 0 && number == "0" ? "<0.01" : number) \(unit.rawValue)"
    }
}

struct PlanDraft: Equatable {
    var plan: Plan
    var limit: String
    var prefixes: String
    var reading = ""
    private(set) var remaining = false

    init(_ plan: Plan) {
        self.plan = plan
        limit = plan.quota > 0 ? Amount.text(plan.quota, factor: plan.unit.bytes) : ""
        prefixes = plan.prefixes.joined(separator: ", ")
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

    var validationError: String? {
        let result = value
        guard !result.name.isEmpty else { return tr("请填写套餐名称", "Enter a plan name") }
        if ([result.name, result.shortName] + result.prefixes).contains(where: { $0.contains("://") }) {
            return tr("请仅输入名称或前缀，不要粘贴链接", "Enter a name or prefix without a URL")
        }
        guard result.quota > 0 else { return tr("请输入大于零的总额度", "Enter a positive allowance") }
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
        conflicts = result.conflicts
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
            if count > 1 { overlap.insert(node.id) }
            if count > 0, let owner = result.owners[node.id], owner != plan.id {
                elsewhere.insert(node.id)
            }
        }
        self.elsewhere = elsewhere
        duplicates = overlap
    }
}
