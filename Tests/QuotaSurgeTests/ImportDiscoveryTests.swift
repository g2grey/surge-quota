import Foundation
import QuotaCore
import Testing
@testable import QuotaSurge

private let profile = """
# ignored = select, policy-path=https://hidden.invalid
Direct = select, DIRECT
Sea pool = select, policy-path=https://test.invalid/list?token=dummy, external-policy-name-prefix="Sea ", policy-regex-filter="A,B"
Sea second = smart, policy-path="https://test.invalid/list?token=dummy", external-policy-name-prefix="Sea "
Hills = fallback, policy-path=https://test.invalid/b, external-policy-name-prefix="H|"
Nested = select, include-other-group="Sea pool,Hills"
Mixed = select, include-all-proxies=true, policy-path=https://test.invalid/mix
Unsafe = select, Other, policy-path=https://test.invalid/other
"""
private let leaves = [
    Node(id: "a", name: "Sea Left", groups: [opaqueID("Sea pool"): "Sea pool", opaqueID("Sea second"): "Sea second"]),
    Node(id: "b", name: "H|Left", groups: [opaqueID("Hills"): "Hills"]),
    Node(id: "c", name: "Right", groups: [opaqueID("Mixed"): "Mixed", opaqueID("Unsafe"): "Unsafe"])
]

@Test func localScanCombinesExternalGroupsExcludesMixedAndNested() throws {
    let scan = SourceScan(section: profile, nodes: leaves)
    let rows = scan.candidates
    #expect(rows.count == 2)
    let first = try #require(rows.first)
    #expect(first.matched == 1 && first.plan.name == "Sea" && first.canFetch)
    #expect(first.plan.groupIDs.count == 2)
    #expect(first.plan.prefixes.isEmpty && first.plan.nodeIDs.isEmpty)
    #expect(first.plan.quota == 0 && first.used == nil)
    #expect(!first.id.contains("dummy"))
    let stored = try JSONEncoder().encode(first.plan)
    #expect(!String(decoding: stored, as: UTF8.self).contains("dummy"))
    #expect(!String(decoding: stored, as: UTF8.self).contains("Sea Left"))
}

@Test func linkUsesLocalSourcePrefixAndRejectsOtherProvider() throws {
    let scan = SourceScan(section: profile, nodes: leaves)
    let link = try #require(URL(string: "https://test.invalid/list?token=dummy"))
    let source = try #require(scan.candidates.first)
    let row = try scan.match(url: link, names: ["Left", "Info"], title: nil)
    #expect(row.id == source.id && row.plan.groupIDs == source.plan.groupIDs)
    #expect(row.matched == 1)
    #expect(throws: ImportError.self) { try scan.match(url: link, names: ["Different"], title: nil) }
}

@Test func linkWithoutLocalSourceOnlyUsesExactNamesAndNeverFallsBackToMixedGroups() throws {
    let scan = SourceScan(section: "", nodes: leaves)
    let link = try #require(URL(string: "https://test.invalid/standalone"))
    let row = try scan.match(url: link, names: ["Right"], title: "Hill")
    #expect(row.plan.name == "Hill" && row.plan.nodeIDs == ["c"] && row.plan.groupIDs.isEmpty)
    #expect(throws: ImportError.self) { try scan.match(url: link, names: ["Left"], title: nil) }
}

@Test func malformedSourcesDoNotBecomeOutboundRequests() {
    let bad = """
    One = select, policy-path=http://plain.invalid/a
    Two = select, policy-path="https://broken.invalid/list
    Three = select, policy-path=https://host.invalid, include-other-group=B
    Four = select, policy-path=https://host.invalid/s, policy-path=https://host.invalid/t
    Five = select, policy-path=https://u:p@host.invalid/
    """
    let scan = SourceScan(section: bad, nodes: [])
    #expect(scan.candidates.filter { $0.canFetch }.isEmpty)
}

private actor MockSubscription {
    private(set) var count = 0
    func fetch(_ url: URL) throws -> SubscriptionResponse {
        count += 1
        guard url.path == "/list" else { throw URLError(.notConnectedToInternet) }
        let body = Data("[Proxy]\nLeft = ss, host.invalid, 443\n[Proxy Group]\nIgnore = select, policy-path=https://ignored.invalid/".utf8)
        return SubscriptionResponse(body: body, userInfo: "upload=8;download=23;total=30;expire=999", title: nil)
    }
}

@Test func importRetriesOnlyExplicitSelectionsAndIsolatesServiceErrors() async throws {
    let scan = SourceScan(section: profile, nodes: leaves)
    let fake = MockSubscription()
    let ids = Set(scan.candidates.map(\.id))
    let rows = try await scan.readUsage(ids) { try await fake.fetch($0) }
    #expect(await fake.count == 2)
    #expect(rows.count == 2 && rows[0].overLimit && rows[0].used == 30)
    #expect(rows[1].failed && rows[1].plan.quota == 0 && rows[1].used == nil)
    #expect(rows[1].matched == 1)
    let pasted = try await scan.readLink("https://test.invalid/list?token=dummy") { try await fake.fetch($0) }
    #expect(pasted.id == rows[0].id && pasted.used == 30 && pasted.plan.groupIDs == rows[0].plan.groupIDs)
    #expect(await fake.count == 3)
    await #expect(throws: ImportError.changedSource) {
        try await scan.readUsage(["missing"]) { try await fake.fetch($0) }
    }
    await #expect(throws: ImportError.invalidLink) {
        try await scan.readLink("file:///private/test") { try await fake.fetch($0) }
    }
    #expect(await fake.count == 3)
}

@Test func changedSourceOrMembershipCannotUseOldConfirmation() throws {
    let scan = SourceScan(section: profile, nodes: leaves)
    let first = try #require(scan.candidates.first)
    let selection = ImportSelection(plan: first.plan, used: nil, sourceID: first.id)
    try scan.validate([selection])
    let moved = SourceScan(section: profile.replacingOccurrences(of: "dummy", with: "other"), nodes: leaves)
    #expect(throws: ImportError.changedSource) { try moved.validate([selection]) }
    let more = SourceScan(section: profile, nodes: leaves + [Node(id: "d", name: "Sea New", groups: [opaqueID("Sea pool"): "Sea pool"])])
    #expect(throws: ImportError.changedSource) { try more.validate([selection]) }
}

@Test func prefixMismatchAndSharedLabelsNeverSilentlyAddAWholeGroup() throws {
    let extra = Node(id: "unexpected", name: "Other", groups: [opaqueID("Sea pool"): "Sea pool"])
    let mixed = SourceScan(section: profile, nodes: leaves + [extra])
    #expect(!mixed.candidates.contains { $0.plan.groupIDs.contains(opaqueID("Sea pool")) })
    let link = try #require(URL(string: "https://test.invalid/unrelated"))
    let one = SourceScan(section: "One = select, policy-path=https://test.invalid/one, external-policy-name-prefix=Sea",
                         nodes: [Node(id: "a", name: "SeaLeft", groups: [opaqueID("One"): "One"])])
    #expect(throws: ImportError.mismatch) { try one.match(url: link, names: ["Left", "Lake"], title: nil) }
}

@Test func fullOfflineImportUsesOneBaselineAndKeepsProviderDataOutOfState() async throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
    let command = path.appendingPathComponent("stub")
    let script = """
    #!/bin/sh
    case "$*" in
    'profile section get Proxy Group') echo 'Blue = select, policy-path=https://test.invalid/list?token=synthetic, external-policy-name-prefix="Sea "' ;;
    '--raw dump policy-group-sub-policies') echo '{"map":{"Blue":[{"name":"Sea Left","isGroup":false}]}}' ;;
    '--raw dump traffic-stat POLICY-NAME::') echo '{"result":{"POLICY-NAME::stream::IN":{"total":999}}}' ;;
    'dump traffic-stat POLICY-NAME::') echo 'Sea Left [POLICY-NAME::stream::IN]:' ;;
    *) exit 17 ;;
    esac
    """
    try script.write(to: command, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: command.path)
    let fake = MockSubscription()
    let client = SurgeClient(executable: command, fetch: { try await fake.fetch($0) })
    let preview = try await client.discover()
    let source = try #require(preview.rows.first)
    #expect(await fake.count == 0)
    let rows = try await client.readUsage([source.id])
    let row = try #require(rows.first)
    let byLink = try await client.readLink("https://test.invalid/list?token=synthetic")
    #expect(byLink.rows.first?.id == row.id && byLink.rows.first?.used == row.used)
    #expect(row.overLimit && row.plan.quota == 30 && row.used == 30)
    let selection = ImportSelection(plan: row.plan, used: row.used, sourceID: source.id)
    let sample = try await client.prepareImport([selection])
    let dir = path.appendingPathComponent("data")
    let journal = try Journal(file: StateFile(directory: dir))
    let snapshot = try await journal.edit(.addPlans([selection], sample), now: sample.date)
    #expect(await fake.count == 2)
    #expect(snapshot.state.ledger.accounts[row.plan.id]?.used == 30)
    let saved = try String(contentsOf: dir.appendingPathComponent("state.json"), encoding: .utf8)
    for forbidden in ["test.invalid", "synthetic", "Sea Left", "policy-path", source.id] {
        #expect(!saved.contains(forbidden))
    }
}

@Test func standaloneProfileCanMatchObservedNodesWithoutAGroup() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let tool = root.appendingPathComponent("cli")
    let script = """
    #!/bin/sh
    case "$*" in
    '--raw dump policy-group-sub-policies') echo '{"map":{}}' ;;
    '--raw dump traffic-stat POLICY-NAME::') echo '{"result":{"POLICY-NAME::a::OUT":{"total":12}}}' ;;
    'dump traffic-stat POLICY-NAME::') echo 'Left [POLICY-NAME::a::OUT]:' ;;
    *) exit 9 ;;
    esac
    """
    try script.write(to: tool, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
    let fake = MockSubscription()
    let client = SurgeClient(executable: tool, fetch: { try await fake.fetch($0) })
    let result = try await client.readLink("https://test.invalid/list")
    let row = try #require(result.rows.first)
    let plan = row.plan
    #expect(plan.nodeIDs == [opaqueID("Left")])
    #expect(plan.groupIDs.isEmpty)
    let item = ImportSelection(plan: plan, used: row.used, sourceID: row.id, confirmedNameMatch: true)
    let sample = try await client.prepareImport([item])
    #expect(sample.nodes == result.nodes)
    #expect(await fake.count == 1)
}

@Test func suggestedNamesCannotCopyDomainsOrEncodedLinksFromConfiguration() throws {
    let text = """
    service.example.invalid = select, policy-path=https://test.invalid/a, external-policy-name-prefix="https%3A%2F%2F"
    """
    let scan = SourceScan(section: text, nodes: [])
    let name = try #require(scan.candidates.first?.plan.name)
    #expect(!name.contains(".") && !name.contains("%"))
}

@Test func cannotUseAnUnrelatedSingleSharedNameAsALinkBinding() throws {
    let scan = SourceScan(section: "", nodes: leaves)
    let link = try #require(URL(string: "https://unrelated.invalid/list"))
    #expect(throws: ImportError.mismatch) {
        try scan.match(url: link, names: ["Right", "Unrelated", "New"], title: nil)
    }
}

@Test func differentLinksNeverClaimKnownNodesByNameEvenWithIdenticalLists() throws {
    let group = opaqueID("Pool")
    let section = "Pool = select, policy-path=https://a.invalid/list, external-policy-name-prefix=Sea"
    let nodes = [Node(id: "a", name: "SeaEast", groups: [group: "Pool"]),
                 Node(id: "b", name: "SeaWest", groups: [group: "Pool"])]
    let scan = SourceScan(section: section, nodes: nodes)
    let other = try #require(URL(string: "https://b.invalid/list"))
    for names: Set<String> in [["East", "West"], ["SeaEast"], ["SeaEast", "SeaWest"]] {
        #expect(throws: ImportError.mismatch) { try scan.match(url: other, names: names, title: nil) }
    }
    let exact = try #require(URL(string: "https://a.invalid/list"))
    #expect(try scan.match(url: exact, names: ["East", "West"], title: nil).plan.groupIDs == [group])
}

@Test func oneSharedNameCannotBeSavedWithoutConfirmation() throws {
    let nodes = [Node(id: "east", name: "East")]
    let scan = SourceScan(section: "", nodes: nodes)
    for host in ["a.invalid", "b.invalid"] {
        let url = try #require(URL(string: "https://\(host)/list"))
        let row = try scan.match(url: url, names: ["East"], title: nil)
        let unconfirmed = ImportSelection(plan: row.plan, used: 0, sourceID: row.id)
        #expect(throws: ImportError.mismatch) { try scan.validate([unconfirmed]) }
    }
}

@Test func manualConfirmationOnlyCoversReviewedNodesAndIdentities() throws {
    let group = opaqueID("Pool")
    let nodes = [Node(id: "east", name: "East", groups: [group: "Pool"]),
                 Node(id: "west", name: "West")]
    let counters = ["a": Counter(nodeID: "east", total: 1)]
    let scan = SourceScan(section: "", nodes: nodes, counters: counters)
    let link = try #require(URL(string: "https://a.invalid/list"))
    let row = try scan.match(url: link, names: ["East", "West"], title: nil)
    let confirmed = ImportSelection(plan: row.plan, used: 0, sourceID: row.id, confirmedNameMatch: true)
    let advanced = SourceScan(section: "", nodes: nodes.reversed(), counters: ["a": Counter(nodeID: "east", total: 54)])
    try advanced.validate([confirmed])
    let changed = [
        SourceScan(section: "", nodes: [nodes[0]], counters: counters),
        SourceScan(section: "", nodes: nodes, counters: ["b": Counter(nodeID: "east", total: 54)]),
        SourceScan(section: "", nodes: nodes, counters: ["a": Counter(nodeID: "west", total: 54)]),
        SourceScan(section: "", nodes: [Node(id: "east", name: "East"), nodes[1]], counters: counters),
        SourceScan(section: "Pool = select, policy-path=https://b.invalid/list", nodes: nodes, counters: counters)
    ]
    for next in changed {
        #expect(throws: ImportError.changedSource) { try next.validate([confirmed]) }
    }
}
