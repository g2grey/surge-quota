import Foundation
import QuotaCore

public struct SurgeClient: Sendable {
    private let process: CLIProcess
    private let reader: SnapshotReader
    private let fetchSubscription: SourceScan.Fetch

    public init() {
        self.init(executable: nil)
    }

    // Internal injection for synthetic, offline process fixtures only.
    init(executable: URL?, timeout: TimeInterval = 8,
         fetch: @escaping SourceScan.Fetch = SubscriptionTransport.fetch) {
        self.fetchSubscription = fetch
        let cli = CLIProcess(executable: executable, timeout: timeout)
        self.process = cli
        self.reader = SnapshotReader(process: cli)
    }

    @MainActor public func checkInstallation(requireRunning: Bool = true) throws {
        if process.executable == nil {
            _ = try CLIProcess.installedCLI(importing: true, requireRunning: requireRunning)
        }
    }

    public func sample(forceMapping: Bool = false) async throws -> Sample {
        try await reader.read(forceMapping: forceMapping)
    }

    public func prepareImport(_ selections: [ImportSelection]) async throws -> Sample {
        let sample = try await reader.read(forceMapping: true)
        try await linkScan(sample).validate(selections)
        return sample
    }

    /// Only for import and provider review. Never inspect profile text on a sampling timer.
    private func groupSection() async throws -> String {
        let data = try await process.dump(["profile", "section", "get", "Proxy Group"])
        guard let text = String(data: data, encoding: .utf8) else { throw SurgeError.incompatible }
        return text
    }

    func scanForImport() async throws -> (scan: SourceScan, nodes: [Node]) {
        let section = try await groupSection()
        let groups = try await process.dump(["--raw", "dump", "policy-group-sub-policies"])
        let nodes = Array(Catalog(try decode(groups)).nodes.values).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return (SourceScan(section: section, nodes: nodes), nodes)
    }

    public func discover() async throws -> (rows: [ImportCandidate], nodes: [Node]) {
        let result = try await scanForImport()
        return (result.scan.candidates, result.nodes)
    }

    public func readUsage(_ ids: Set<String>) async throws -> [ImportCandidate] {
        let result = try await scanForImport()
        return try await result.scan.readUsage(ids, fetch: fetchSubscription)
    }

    private func linkScan(_ sample: Sample) async throws -> SourceScan {
        // A standalone profile can have observed proxies but no Proxy Group section.
        let section = sample.nodes.allSatisfy { $0.groups.isEmpty } ? "" : try await groupSection()
        return SourceScan(section: section, nodes: sample.nodes, counters: sample.counters)
    }

    /// No network access. The user reviews the current host before authorizing a request.
    public func providerSource(for id: UUID, plans: [Plan]) async throws -> ProviderSource {
        try await providerSnapshot(for: id, plans: plans).source
    }

    public func resourceEvents() async throws -> [String:Date] {
        let data = try await process.dump(["--raw", "external-resource", "list"])
        return try ResourceEvents.parse(data, now: Date())
    }

    private func verify(_ current: ProviderSource, against source: ProviderSource) throws {
        guard current.resource == source.resource, current.binding == source.binding else { throw ImportError.changedSource }
        guard current == source else { throw ImportError.mismatch }
    }

    public func readProvider(_ source: ProviderSource, plans: [Plan],
                             beforeFetch: @Sendable (Sample) async throws -> Void = { _ in }) async throws -> ProviderReading {
        let current = try await providerSnapshot(for: source.planID, plans: plans)
        try verify(current.source, against: source)
        try await beforeFetch(current.sample)
        try Task.checkCancellation()
        let usage: (used: Int64, overLimit: Bool, expiresAt: Date?)
        do { usage = try await current.scan.providerUsage(source, fetch: fetchSubscription) }
        catch let suggestion as TextUsage {
            _ = try await prepareCalibration(source, plans: plans)
            throw suggestion
        }
        // Don't bill local traffic from before the reply a second time.
        let anchor = try await prepareCalibration(source, plans: plans)
        guard usage.expiresAt.map({ $0 > Date() }) ?? true else { throw ImportError.unavailable }
        return ProviderReading(used: usage.used, overLimit: usage.overLimit, expiresAt: usage.expiresAt, anchor: anchor)
    }

    public func prepareCalibration(_ source: ProviderSource, plans: [Plan]) async throws -> Sample {
        let current = try await providerSnapshot(for: source.planID, plans: plans)
        try verify(current.source, against: source)
        return current.sample
    }

    private func providerSnapshot(for id: UUID, plans: [Plan]) async throws
        -> (source: ProviderSource, scan: SourceScan, sample: Sample) {
        guard let plan = plans.first(where: { $0.id == id }), !plan.groupIDs.isEmpty,
              plan.nodeIDs.isEmpty, plan.prefixes.isEmpty else { throw ImportError.mismatch }
        let (sample, catalog) = try await reader.snapshot(forceMapping: true, verifying: plan.groupIDs)
        guard plan.groupIDs.isDisjoint(with: catalog.ambiguousGroups),
              plan.groupIDs.isSubset(of: catalog.groupNames.map(opaqueID)) else { throw ImportError.mismatch }
        let scan = try await linkScan(sample)
        let source = try scan.provider(for: id, plans: plans, hashes: catalog.hashes)
        try Task.checkCancellation()
        return (source, scan, sample)
    }

    public func readLink(_ link: String) async throws -> (rows: [ImportCandidate], nodes: [Node]) {
        guard SourceScan.link(link) != nil else { throw ImportError.invalidLink }
        let sample = try await reader.read(forceMapping: true)
        guard !sample.nodes.isEmpty else { throw ImportError.mismatch }
        let scan = try await linkScan(sample)
        let row = try await scan.readLink(link, fetch: fetchSubscription)
        return ([row], sample.nodes)
    }

    public func speeds() async throws -> [String:Double] {
        let data = try await process.dump(["--raw", "dump", "traffic"])
        guard let values = try Traffic.parse(data) else { throw SurgeError.incompatible }
        return values
    }

    public func watch(onSpeeds: @escaping @Sendable ([String:Double]) -> Void) async throws {
        try await process.watch { line in
            if let values = try Traffic.parse(line) { onSpeeds(values) }
        }
    }
}

private struct Reply<Value: Decodable>: Decodable {
    enum CodingKeys: String, CodingKey { case error }
    let value: Value

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard !container.contains(.error) else { throw SurgeError.offline }
        value = try Value(from: decoder)
    }
}

private func decode<Value: Decodable>(_ data: Data) throws -> Value {
    // JSONDecoder errors can include a policy name, key or invalid input excerpt.
    do { return try JSONDecoder().decode(Reply<Value>.self, from: data).value }
    catch let error as SurgeError { throw error }
    catch { throw SurgeError.incompatible }
}

private struct Traffic: Decodable {
    struct Speed: Decodable {
        let inCurrentSpeed: Double
        let outCurrentSpeed: Double
    }
    let connector: [String:Speed]?
    let result: String?

    static func parse(_ frame: Data) throws -> [String:Double]? {
        let message: Traffic = try decode(frame)
        guard let connectors = message.connector else {
            if message.result != nil { return nil } // initial subscription confirmation
            throw SurgeError.incompatible
        }
        var speeds = [String:Double]()
        for (name, value) in connectors where !Ownership.isBuiltIn(name) {
            let speed = value.inCurrentSpeed + value.outCurrentSpeed
            guard value.inCurrentSpeed >= 0, value.outCurrentSpeed >= 0, speed.isFinite else {
                throw SurgeError.incompatible
            }
            speeds[opaqueID(name)] = speed
        }
        return speeds
    }
}

private struct Totals: Decodable {
    struct Record: Decodable {
        let total: Int64
        let displayName: String?
    }
    let result: [String:Record]

    enum CodingKeys: String, CodingKey { case result }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        result = try container.decode([String:Record].self, forKey: .result)
        guard result.allSatisfy({ key, record in
            record.total >= 0 && key.hasPrefix("POLICY-NAME::") &&
            (key.hasSuffix("::IN") || key.hasSuffix("::OUT"))
        }) else { throw SurgeError.incompatible }
    }
}

private struct PolicyGroups: Decodable {
    struct Member: Decodable {
        let name: String
        let isGroup: Bool
        let lineHash: String?
    }
    let map: [String:[Member]]
}

/// One entry per unique leaf, irrespective of how many (possibly nested) groups refer to it.
private struct Catalog: Sendable {
    var nodes = [String:Node]()
    var hashes = [String:String]()
    var ambiguous = Set<String>()
    var ambiguousGroups = Set<String>()
    var groupNames: Set<String>

    init(_ groups: PolicyGroups) {
        groupNames = Set(groups.map.keys)
        for group in groupNames {
            let groupID = opaqueID(group)
            var pending = [group]
            var seen = Set<String>()
            while let current = pending.popLast() {
                guard seen.insert(current).inserted else { continue }
                for member in groups.map[current] ?? [] {
                    let name = member.name
                    if member.isGroup {
                        pending.append(name)
                        continue
                    }
                    guard !Ownership.isBuiltIn(name), !groupNames.contains(name),
                          !ambiguous.contains(name) else { continue }
                    if let hash = member.lineHash, !hash.isEmpty {
                        if let known = hashes[name], known != hash {
                            ambiguous.insert(name)
                            nodes.removeValue(forKey: name)
                            continue
                        }
                        hashes[name] = hash
                    }
                    nodes[name, default: Node(id: opaqueID(name), name: name)].groups[groupID] = group
                }
            }
        }
        // Filtering unusable leaves is fine for incremental metering. A provider
        // reading, however, must be attributable to the entire external group.
        for (name, members) in groups.map where members.contains(where: {
            $0.isGroup || ambiguous.contains($0.name) || groupNames.contains($0.name)
        }) {
            ambiguousGroups.insert(opaqueID(name))
        }
    }
}

private struct Mapping: Sendable {
    let names: [String:String]
    let catalog: Catalog
    let refreshAfter: ContinuousClock.Instant

    init(rendered: Data, groups: Data) throws {
        self.catalog = Catalog(try decode(groups))
        guard let text = String(data: rendered, encoding: .utf8) else { throw SurgeError.incompatible }
        var names = [String:String]()
        // A node name can contain brackets. Only the last bracketed suffix is the key.
        for line in text.split(whereSeparator: \.isNewline) {
            var title = line.trimmingCharacters(in: .whitespaces)
            if title.last == ":" { title.removeLast() }
            guard title.last == "]", let start = title.lastIndex(of: "[") else { continue }
            let key = String(title[title.index(after: start)...].dropLast())
            let name = title[..<start].trimmingCharacters(in: .whitespaces)
            guard key.hasPrefix("POLICY-NAME::"), !name.isEmpty else { continue }
            if let old = names[key], old != name { throw SurgeError.incompatible }
            names[key] = name
        }
        self.names = names
        self.refreshAfter = .now.advanced(by: .seconds(60))
    }

    func requiresRefresh(_ totals: Totals) -> Bool {
        if .now >= refreshAfter { return true }
        return totals.result.contains { key, record in
            guard let known = names[key] else { return true }
            return record.displayName.map { $0 != known } ?? false
        }
    }

    func sample(_ totals: Totals, at date: Date, verifying groups: Set<String>) throws -> Sample {
        if !totals.result.isEmpty && names.isEmpty { throw SurgeError.incompatible }
        var nodes = catalog.nodes
        var counters = [String:Counter]()
        var unknown = 0
        for (key, record) in totals.result {
            guard let name = names[key], record.displayName == nil || record.displayName == name else {
                // Do not let an unrelated unknown key disable provider reads for every plan.
                if !groups.isEmpty {
                    for case let hint? in [names[key], record.displayName] {
                        if let node = nodes[hint], !groups.isDisjoint(with: node.groups.keys) {
                            throw ImportError.mismatch
                        }
                    }
                }
                unknown += 1
                continue
            }
            if Ownership.isBuiltIn(name) { continue }
            guard !catalog.ambiguous.contains(name), !catalog.groupNames.contains(name) else {
                unknown += 1
                continue
            }
            let node = nodes[name] ?? Node(id: opaqueID(name), name: name)
            nodes[name] = node
            let identity = catalog.hashes[name].map { key + "\u{0}" + $0 } ?? key
            counters[opaqueID(identity)] = Counter(nodeID: node.id, total: record.total)
        }
        return Sample(date: date, nodes: nodes.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }, counters: counters, unknown: unknown)
    }
}

private actor SnapshotReader {
    private let process: CLIProcess
    private var cache: Mapping?
    private let command = ["dump", "traffic-stat", "POLICY-NAME::"]

    init(process: CLIProcess) { self.process = process }

    func read(forceMapping: Bool = false) async throws -> Sample {
        try await snapshot(forceMapping: forceMapping).0
    }

    func snapshot(forceMapping: Bool, verifying groups: Set<String> = []) async throws -> (Sample, Catalog) {
        let data = try await process.dump(["--raw"] + command)
        let sampleTime = Date()
        let totals: Totals = try decode(data)
        let mapping: Mapping
        if let cache, !forceMapping, !cache.requiresRefresh(totals) {
            mapping = cache
        } else {
            let rendered = try await process.dump(command)
            let groups = try await process.dump(["--raw", "dump", "policy-group-sub-policies"])
            try Task.checkCancellation()
            mapping = try Mapping(rendered: rendered, groups: groups)
            cache = mapping
        }
        try Task.checkCancellation()
        return (try mapping.sample(totals, at: sampleTime, verifying: groups), mapping.catalog)
    }
}
