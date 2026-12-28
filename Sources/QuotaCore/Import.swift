import Foundation

/// Parse once with the same rules for the host preview and the actual request.
/// Never decode an escaped host into text that could look like a path or credentials.
public enum SubscriptionLink {
    public static func parse(_ text: String) -> URL? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard input.utf8.count <= 8192, !input.contains(where: { $0.isWhitespace || $0.isNewline }),
              let url = URL(string: input, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == "https", let host = url.host(percentEncoded: true),
              !host.isEmpty, !host.contains("%"), url.user == nil, url.password == nil else { return nil }
        return url
    }

    public static func resource(_ text: String) -> String? {
        guard let url = parse(text) else { return nil }
        // Fragments never reach the server. Preserve query order and percent escapes.
        return opaqueID(String(url.absoluteString.prefix { $0 != "#" }))
    }

    public static func host(_ text: String) -> String? {
        parse(text)?.host(percentEncoded: true)
    }
}

/// Preview-only information. Never serialize sources or carry subscription URLs into the ledger.
public struct ImportCandidate: Identifiable, Equatable, Sendable {
    public var id: String
    public var plan: Plan
    public var matched: Int
    public var canFetch: Bool
    public var used: Int64?
    public var overLimit: Bool
    public var failed: Bool
    public var suggestion: TextUsage?

    public init(id: String, plan: Plan, matched: Int, canFetch: Bool = false,
                used: Int64? = nil, overLimit: Bool = false, failed: Bool = false) {
        self.id = id
        self.plan = plan
        self.matched = matched
        self.canFetch = canFetch
        self.used = used
        self.overLimit = overLimit
        self.failed = failed
    }
}

public struct ImportSelection: Sendable {
    public let plan: Plan
    public let used: Int64?
    public let sourceID: String?
    public let confirmedNameMatch: Bool
    public init(plan: Plan, used: Int64?, sourceID: String? = nil, confirmedNameMatch: Bool = false) {
        self.sourceID = sourceID
        self.plan = plan
        self.used = used
        self.confirmedNameMatch = confirmedNameMatch
    }
}

public enum ImportError: Error, Equatable, Sendable {
    case invalidLink, unavailable, mismatch, conflict, changedSource, allowance, incomplete
}

extension Ledger {
    /// Check each binding independently. Explicit nodes must never take over a different
    /// plan's prefix/group, even though the regular manual editor supports that override.
    mutating func addPlans(_ additions: [ImportSelection], sample: Sample, now: Date,
                           reminders: Reminders, boundary: Date? = nil) throws -> [Notice] {
        guard !additions.isEmpty else { throw ImportError.conflict }
        let old = Ownership(plans: plans, nodes: sample.nodes)
        var taken = Set(old.owners.keys).union(old.conflicts)
        var ids = Set(plans.map(\.id))
        var groups = Set(plans.flatMap(\.groupIDs))
        var manual = Set(plans.flatMap(\.nodeIDs))
        for item in additions {
            let plan = item.plan
            guard plan.nodeIDs.isEmpty || item.confirmedNameMatch else { throw ImportError.mismatch }
            let incoming = Set(Ownership(plans: [plan], nodes: sample.nodes).owners.keys)
            guard !incoming.isEmpty, ids.insert(plan.id).inserted, incoming.isDisjoint(with: taken),
                  groups.isDisjoint(with: plan.groupIDs), manual.isDisjoint(with: plan.nodeIDs),
                  plan.prefixes.isEmpty, !plan.name.contains("://"),
                  !sample.nodes.contains(where: { $0.name == plan.name }) else { throw ImportError.conflict }
            taken.formUnion(incoming)
            groups.formUnion(plan.groupIDs)
            manual.formUnion(plan.nodeIDs)
        }
        var draft = self
        var events = [Notice]()
        for item in additions {
            events += try draft.save(item.plan, used: item.used, sample: sample, now: now, reminders: reminders, boundary: boundary)
        }
        self = draft
        return events
    }
}
