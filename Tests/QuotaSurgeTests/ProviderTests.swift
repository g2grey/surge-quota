import Foundation
import QuotaCore
import Testing
@testable import QuotaSurge

private let section = """
Coast = select, policy-path=https://test.invalid/list?token=synthetic, external-policy-name-prefix="Sea "
South = smart, policy-path=https://test.invalid/list?token=synthetic, external-policy-name-prefix="Sea "
"""
private let members = [
    Node(id: "left", name: "Sea Left", groups: [opaqueID("Coast"): "Coast"]),
    Node(id: "right", name: "Sea Right", groups: [opaqueID("South"): "South"])
]

private func coast() -> Plan {
    var plan = Plan()
    plan.groupIDs = [opaqueID("Coast"), opaqueID("South")]
    plan.name = "Plan"
    plan.quota = 100
    return plan
}

private func reply(_ header: String, names: [String] = ["Left", "Right"]) -> SubscriptionResponse {
    let text = names.map { "\($0) = https, test.invalid, 443" }.joined(separator: "\n")
    return SubscriptionResponse(body: Data(text.utf8), userInfo: header, title: nil)
}

@Test func providerNeedsOneCompleteAndExclusiveGroupBinding() throws {
    let plan = coast()
    let scan = SourceScan(section: section, nodes: members)
    let source = try scan.provider(for: plan.id, plans: [plan])
    #expect(source.host == "test.invalid")
    #expect(!String(reflecting: source).contains("synthetic"))
    // The GET can itself create the first counter. The post-response anchor,
    // not the preflight lookup, establishes the set of keys to track.
    let started = SourceScan(section: section, nodes: members, counters: ["in": Counter(nodeID: "left", total: 23)])
    #expect(try started.provider(for: plan.id, plans: [plan]) == source)
    var prefix = plan, manual = plan, partial = plan
    prefix.prefixes = ["Sea"]
    manual.nodeIDs = ["left"]
    partial.groupIDs.remove(opaqueID("South"))
    var conflict = Plan(), claim = Plan()
    conflict.prefixes = ["Sea"]
    claim.nodeIDs = ["right"]
    for plans in [[], [prefix], [manual], [partial], [plan, conflict], [plan, claim]] {
        #expect(throws: ImportError.self) { try scan.provider(for: plan.id, plans: plans) }
    }
    var shared = members
    shared[0].groups[opaqueID("Other")] = "Other"
    for invalid in [
        SourceScan(section: section, nodes: []),
        SourceScan(section: section + "\nOther = select, policy-path=https://test.invalid/other", nodes: shared),
        SourceScan(section: section + "\nCoast = select, policy-path=https://test.invalid/other", nodes: members),
        SourceScan(section: section.replacingOccurrences(of: "https:", with: "http:"), nodes: members),
        SourceScan(section: section.replacingOccurrences(of: "smart,", with: "smart,Other,"), nodes: members)
    ] {
        #expect(throws: ImportError.self) { try invalid.provider(for: plan.id, plans: [plan]) }
    }
}

@Test func providerRequiresMatchingBytesValidExpiryAndVerifiedMembers() async throws {
    let plan = coast()
    let scan = SourceScan(section: section, nodes: members)
    let source = try scan.provider(for: plan.id, plans: [plan])
    let valid = "total=100;upload=70;download=31"
    let filtered = try await scan.providerUsage(source) { _ in
        reply("total=100;upload=0;download=0", names: ["Left", "Right", "Not in local filter"])
    }
    #expect(filtered.used == 0 && !filtered.overLimit)
    for suffix in ["", ";expire=0", ";EXPIRE=4102444800"] {
        let value = try await scan.providerUsage(source) { _ in reply(valid + suffix) }
        #expect(value.used == 100 && value.overLimit)
        #expect(value.expiresAt == (suffix.contains("4102444800") ? Date(timeIntervalSince1970: 4102444800) : nil))
    }
    for header in ["total=101;upload=1;download=2", "total=100;download=10", valid + ";expire=1",
                   valid + ";expire=-1", valid + ";expire", valid + ";expire=0;expire=0", valid + ";expire=test"] {
        await #expect(throws: ImportError.self) {
            try await scan.providerUsage(source) { _ in reply(header) }
        }
    }
    for names in [["Unknown"], ["Left"]] {
        await #expect(throws: ImportError.self) {
            try await scan.providerUsage(source) { _ in reply(valid, names: names) }
        }
    }
}

private actor Requests {
    private(set) var count = 0

    func fetch(_ url: URL) -> SubscriptionResponse {
        #expect(url.absoluteString == "https://test.invalid/list?token=synthetic")
        count += 1
        return reply("total=100;upload=3;download=5")
    }
}

@Test func providerRechecksBeforeAndAfterItsSingleRequestAndOnCommit() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let tool = dir.appendingPathComponent("cli")
    let profile = dir.appendingPathComponent("profile")
    let catalog = dir.appendingPathComponent("catalog")
    let rendered = dir.appendingPathComponent("rendered")
    try "Sea Left [POLICY-NAME::a::IN]:".write(to: rendered, atomically: true, encoding: .utf8)
    let map = """
    {"map":{"Coast":[{"name":"Sea Left","isGroup":false,"lineHash":"alpha"}],
    "South":[{"name":"Sea Right","isGroup":false,"lineHash":"beta"}]}}
    """
    try map.write(to: catalog, atomically: true, encoding: .utf8)
    try section.write(to: profile, atomically: true, encoding: .utf8)
    let script = """
    #!/bin/sh
    cd "$(dirname "$0")" || exit 1
    case "$*" in
    'profile section get Proxy Group') cat profile ;;
    '--raw dump policy-group-sub-policies') cat catalog ;;
    '--raw dump traffic-stat POLICY-NAME::')
        echo '{"result":{"POLICY-NAME::a::IN":{"total":55,"displayName":"Sea Left"},
        "POLICY-NAME::other::OUT":{"total":9,"displayName":"Other"}}}' ;;
    'dump traffic-stat POLICY-NAME::') cat rendered ;;
    *) exit 17 ;;
    esac
    """
    try script.write(to: tool, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)

    let plan = coast()
    let requests = Requests()
    let client = SurgeClient(executable: tool, fetch: { await requests.fetch($0) })
    let source = try await client.providerSource(for: plan.id, plans: [plan])
    let changed = section.replacingOccurrences(of: "synthetic", with: "other")
    try changed.write(to: profile, atomically: true, encoding: .utf8)
    await #expect(throws: ImportError.self) { try await client.readProvider(source, plans: [plan]) }
    #expect(await requests.count == 0)

    try section.write(to: profile, atomically: true, encoding: .utf8)
    let reading = try await client.readProvider(source, plans: [plan])
    #expect(reading.used == 8 && !reading.overLimit && reading.expiresAt == nil)
    #expect(reading.anchor.counters.values.first?.total == 55)
    #expect(reading.anchor.unknown == 1)
    let sample = try await client.prepareCalibration(source, plans: [plan])
    #expect(sample.counters == reading.anchor.counters)
    #expect(await requests.count == 1)

    try "Mismatch [POLICY-NAME::a::IN]:".write(to: rendered, atomically: true, encoding: .utf8)
    await #expect(throws: ImportError.self) { try await client.providerSource(for: plan.id, plans: [plan]) }
    try "Sea Left [POLICY-NAME::a::IN]:".write(to: rendered, atomically: true, encoding: .utf8)

    try map.replacingOccurrences(of: "beta", with: "gamma").write(to: catalog, atomically: true, encoding: .utf8)
    await #expect(throws: ImportError.mismatch) { try await client.prepareCalibration(source, plans: [plan]) }
    let ambiguous = map.replacingOccurrences(of: "Sea Right", with: "Sea Left")
    try ambiguous.write(to: catalog, atomically: true, encoding: .utf8)
    await #expect(throws: ImportError.self) { try await client.providerSource(for: plan.id, plans: [plan]) }

    try map.write(to: catalog, atomically: true, encoding: .utf8)
    let swapping = SurgeClient(executable: tool) { url in
        try changed.write(to: profile, atomically: true, encoding: .utf8)
        return await requests.fetch(url)
    }
    await #expect(throws: ImportError.changedSource) { try await swapping.readProvider(source, plans: [plan]) }
    #expect(await requests.count == 2)
}

@Test func manualTextCandidateNeverBecomesAByteReading() async throws {
    var plan = coast()
    plan.quota = 100 << 30
    let scan = SourceScan(section: section, nodes: members)
    let source = try scan.provider(for: plan.id, plans: [plan])
    do {
        _ = try await scan.providerUsage(source) { _ in
            reply("", names: ["Left", "Right", "剩餘流量 80 GiB"])
        }
        Issue.record("Text must require an explicit fill action")
    } catch let text as TextUsage {
        #expect(text.usage(quota: plan.quota) == 20 << 30)
    }
    await #expect(throws: ImportError.allowance) {
        try await scan.providerUsage(source) { _ in reply("total=100;upload=1;download=1") }
    }
    await #expect(throws: ImportError.incomplete) {
        try await scan.providerUsage(source) { _ in reply("upload=1") }
    }
}
