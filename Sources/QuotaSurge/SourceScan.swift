import Foundation
import QuotaCore

/// Only the host and opaque consent identifiers can leave this module.
public struct ProviderSource: Sendable, Equatable {
    public let host: String
    public let resource: String
    public let binding: String
    let planID: UUID
    fileprivate let quota: Int64
    fileprivate let sourceID: String
    fileprivate let membership: String
}

public struct ProviderReading: Sendable {
    public let used: Int64
    public let overLimit: Bool
    public let expiresAt: Date?
    public let anchor: Sample
}

/// A scan lives for one operation. Links and node names never cross into the ledger.
struct SourceScan: Sendable {
    private struct Group {
        let id: String
        let name: String
        let path: String
        let prefix: String

        init?(_ raw: Substring) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("//"), !line.hasPrefix(";"),
                  let equal = line.firstIndex(of: "=") else { return nil }
            name = line[..<equal].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            id = opaqueID(name)
            let body = line[line.index(after: equal)...]
            // Respect quoted filters, commas in URLs and escaped quotes.
            var quoted = false, escaped = false
            var fields = [String]()
            var field = ""
            for ch in body {
                if ch == "," && !quoted {
                    fields.append(field)
                    field = ""
                    continue
                }
                if !escaped && ch == "\"" { quoted.toggle() }
                escaped = !escaped && ch == "\\"
                field.append(ch)
            }
            guard !quoted else { return nil }
            fields.append(field)
            let kind = fields[0].trimmingCharacters(in: .whitespaces).lowercased()
            guard ["select", "smart", "url-test", "fallback", "load-balance"].contains(kind) else { return nil }
            var parameters = [String:String]()
            for item in fields.dropFirst() {
                // A literal member or included group makes attribution ambiguous.
                guard let pos = item.firstIndex(of: "=") else { return nil }
                let key = item[..<pos].trimmingCharacters(in: .whitespaces).lowercased()
                guard !key.isEmpty, parameters[key] == nil else { return nil }
                var value = item[item.index(after: pos)...].trimmingCharacters(in: .whitespaces)
                if value.hasPrefix("\"") {
                    guard value.count >= 2, value.hasSuffix("\"") else { return nil }
                    value = String(value.dropFirst().dropLast())
                }
                parameters[key] = value
            }
            guard let source = parameters["policy-path"], !source.isEmpty,
                  parameters["include-other-group"] == nil,
                  (parameters["include-all-proxies"] ?? "false").lowercased() == "false" else { return nil }
            path = source
            prefix = parameters["external-policy-name-prefix"] ?? ""
        }
    }

    private struct Source: Sendable {
        let url: URL?
        let members: Set<String>
        let preview: ImportCandidate
    }

    private let nodes: [Node]
    private let counters: [String:Counter]
    private let sources: [Source]
    private let duplicateGroups: Set<String>
    var candidates: [ImportCandidate] { sources.map(\.preview) }

    init(section: String, nodes: [Node], counters: [String:Counter] = [:]) {
        self.nodes = nodes
        self.counters = counters
        let lines = section.split(whereSeparator: \.isNewline)
        var declared = Set<String>()
        var duplicates = Set<String>()
        for line in lines {
            guard let equal = line.firstIndex(of: "=") else { continue }
            let name = line[..<equal].trimmingCharacters(in: .whitespaces)
            guard !name.hasPrefix("#"), !name.hasPrefix("//"), !name.hasPrefix(";") else { continue }
            if !declared.insert(name).inserted { duplicates.insert(opaqueID(name)) }
        }
        duplicateGroups = duplicates
        let groups = lines.compactMap(Group.init)
        let grouped = Dictionary(grouping: groups, by: \.path)
        var seen = Set<String>()
        var found = [Source]()
        let nodeNames = Set(nodes.map(\.name))
        for group in groups where seen.insert(group.path).inserted {
            guard let siblings = grouped[group.path] else { continue }
            var plan = Plan()
            var inconsistent = false
            var members = Set<String>()
            var matched = Set<String>()
            for sibling in siblings {
                plan.groupIDs.insert(sibling.id)
                for node in nodes where node.groups[sibling.id] != nil {
                    guard node.name.hasPrefix(sibling.prefix) else { inconsistent = true; continue }
                    let original = node.name.dropFirst(sibling.prefix.count).trimmingCharacters(in: .whitespaces)
                    guard !original.isEmpty else { inconsistent = true; continue }
                    members.insert(original)
                    matched.insert(node.id)
                }
            }
            guard !inconsistent else { continue }
            let fallback = tr("套餐 ", "Plan ") + String(found.count + 1)
            let prefix = group.prefix.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "[]【】|-_·:：")))
            plan.name = [prefix, group.name].first { value in
                !value.isEmpty && value.count <= 48 && !nodeNames.contains(value) && !members.contains(value) &&
                value.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " _-()（）·")).contains)
            } ?? fallback
            let url = Self.link(group.path)
            let identity = [group.path] + siblings.map { $0.id + ":" + $0.prefix } + matched.sorted()
            let id = opaqueID(identity.joined(separator: "\u{0}"))
            let preview = ImportCandidate(id: id, plan: plan, matched: matched.count, canFetch: url != nil)
            found.append(Source(url: url, members: members, preview: preview))
        }
        sources = found
    }

    static func link(_ text: String) -> URL? {
        SubscriptionLink.parse(text)
    }

    /// Bind a manual review to the observed nodes, memberships and opaque direction
    /// keys. Totals can advance while the sheet is open without invalidating it.
    private func reviewID(for selected: [Node]) -> String {
        let ids = Set(selected.map(\.id))
        let members = selected.map { ([$0.id] + $0.groups.keys.sorted()).joined(separator: ":") }
        let keys = counters.compactMap { key, counter in
            ids.contains(counter.nodeID) ? counter.nodeID + ":" + key : nil
        }
        return opaqueID((members.sorted() + ["|"] + keys.sorted()).joined(separator: "\u{0}"))
    }

    private func hasKnownSource(_ selected: [Node]) -> Bool {
        let groups = Set(selected.flatMap { $0.groups.keys })
        return sources.contains { !groups.isDisjoint(with: $0.preview.plan.groupIDs) }
    }

    /// The user may have switched profiles while filling in the form.
    func validate(_ selections: [ImportSelection]) throws {
        for item in selections {
            if item.plan.groupIDs.isEmpty {
                guard item.confirmedNameMatch else { throw ImportError.mismatch }
                let selected = nodes.filter { item.plan.nodeIDs.contains($0.id) }
                guard !selected.isEmpty, selected.count == item.plan.nodeIDs.count,
                      !hasKnownSource(selected), reviewID(for: selected) == item.sourceID else {
                    throw ImportError.changedSource
                }
            } else {
                guard item.plan.nodeIDs.isEmpty,
                      sources.contains(where: { $0.preview.id == item.sourceID && $0.preview.plan.groupIDs == item.plan.groupIDs })
                else { throw ImportError.changedSource }
            }
        }
    }

    /// Only an exact URL can bind a subscription group. Name matches are suggestions.
    func match(url: URL, names: Set<String>, title: String?) throws -> ImportCandidate {
        if let source = sources.first(where: { $0.url == url }) {
            guard !source.members.isDisjoint(with: names) else { throw ImportError.mismatch }
            return source.preview
        }
        let selected = nodes.filter { names.contains($0.name) && !Ownership.isBuiltIn($0.name) }
        guard !selected.isEmpty, names.count == 1 || selected.count >= 2,
              !hasKnownSource(selected), sources.allSatisfy({ $0.members.isDisjoint(with: names) }) else {
            throw ImportError.mismatch
        }
        var plan = Plan()
        plan.nodeIDs = Set(selected.map(\.id))
        plan.name = title.flatMap { names.contains($0) || nodes.map(\.name).contains($0) ? nil : $0 }
            ?? tr("新套餐", "New plan")
        return ImportCandidate(id: reviewID(for: selected), plan: plan, matched: plan.nodeIDs.count)
    }

    func readLink(_ text: String, fetch: Fetch) async throws -> ImportCandidate {
        guard let url = Self.link(text) else { throw ImportError.invalidLink }
        let payload = try await Self.payload(url, fetch: fetch)
        let row = try match(url: url, names: payload.names, title: payload.title)
        return Self.fill(row, with: payload)
    }

    typealias Fetch = @Sendable (URL) async throws -> SubscriptionResponse

    /// A saved group ID identifies its name, not the original URL. Require the
    /// *current* source to cover exactly this plan and review its host before GET.
    func provider(for id: UUID, plans: [Plan], hashes: [String:String] = [:]) throws -> ProviderSource {
        guard let plan = plans.first(where: { $0.id == id }), plan.nodeIDs.isEmpty, plan.prefixes.isEmpty,
              !plan.groupIDs.isEmpty, plan.groupIDs.isDisjoint(with: duplicateGroups),
              let source = sources.first(where: { $0.preview.plan.groupIDs == plan.groupIDs }),
              !source.members.isEmpty, let url = source.url, let host = url.host(percentEncoded: true),
              !host.contains("%"), let resource = SubscriptionLink.resource(url.absoluteString),
              sources.filter({ $0.url.flatMap { SubscriptionLink.resource($0.absoluteString) } == resource }).count == 1 else { throw ImportError.mismatch }

        let selected = nodes.filter { !plan.groupIDs.isDisjoint(with: $0.groups.keys) }
        let actual = Ownership(plans: plans, nodes: nodes).owners
        let others = Set(sources.filter { $0.preview.id != source.preview.id }.flatMap { $0.preview.plan.groupIDs })
        // An explicit node on another plan can silently take precedence over
        // this group without creating a conflict in the normal metering rules.
        guard selected.allSatisfy({ actual[$0.id] == id && others.isDisjoint(with: $0.groups.keys) })
        else { throw ImportError.conflict }
        // A GET can create a counter. Bind the source to node identities here,
        // and start checking individual direction keys from the reply's anchor.
        let identities = selected.map { node in
            let groups = plan.groupIDs.intersection(node.groups.keys).sorted()
            return ([node.id, hashes[node.name] ?? ""] + groups).joined(separator: ":")
        }
        let membership = opaqueID(identities.sorted().joined(separator: "\u{0}"))
        return ProviderSource(host: host, resource: resource, binding: AutoGrant.binding(resource, plan.groupIDs),
                              planID: id, quota: plan.quota,
                              sourceID: source.preview.id, membership: membership)
    }

    func providerUsage(_ source: ProviderSource, fetch: Fetch) async throws
        -> (used: Int64, overLimit: Bool, expiresAt: Date?) {
        guard let current = sources.first(where: { $0.preview.id == source.sourceID }),
              let url = current.url else { throw ImportError.changedSource }
        try Task.checkCancellation()
        let payload = try await Self.payload(url, fetch: fetch)
        try Task.checkCancellation()
        guard current.members.isSubset(of: payload.names) else { throw ImportError.mismatch }
        let expiry = try payload.activeExpiry(at: Date())
        guard payload.quota == nil || payload.quota == source.quota else { throw ImportError.allowance }
        if let suggestion = payload.suggestion, suggestion.usage(quota: source.quota) != nil {
            throw suggestion
        }
        guard payload.quota == source.quota, let used = payload.used else { throw ImportError.incomplete }
        return (used, payload.overLimit, expiry)
    }

    func readUsage(_ ids: Set<String>, fetch: Fetch) async throws -> [ImportCandidate] {
        let selected = sources.filter { ids.contains($0.preview.id) }
        guard !ids.isEmpty, ids.count == selected.count else { throw ImportError.changedSource }
        var rows = [ImportCandidate]()
        for source in selected {
            try Task.checkCancellation()
            var row = source.preview
            do {
                guard let url = source.url else { throw ImportError.invalidLink }
                let usage = try await Self.payload(url, fetch: fetch)
                guard !source.members.isDisjoint(with: usage.names) else { throw ImportError.mismatch }
                row = Self.fill(row, with: usage)
            } catch {
                try Task.checkCancellation()
                row.failed = true
            }
            rows.append(row)
        }
        return rows
    }

    private static func payload(_ url: URL, fetch: Fetch) async throws -> SubscriptionPayload {
        do {
            let reply = try await fetch(url)
            return try SubscriptionPayload(body: reply.body, userInfo: reply.userInfo, title: reply.title)
        } catch {
            try Task.checkCancellation()
            throw ImportError.unavailable
        }
    }

    private static func fill(_ source: ImportCandidate, with payload: SubscriptionPayload) -> ImportCandidate {
        var row = source
        row.plan.quota = payload.quota ?? 0
        row.used = payload.used
        row.suggestion = payload.suggestion
        row.overLimit = payload.overLimit
        return row
    }
}
