import Foundation
import QuotaCore
import Testing
@testable import QuotaSurge

private struct Fixture {
    let dir: URL
    let executable: URL

    init(_ body: String) throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        executable = dir.appendingPathComponent("fake cli")
        try ("#!/bin/sh\n" + body + "\n").write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }

    func cleanup() throws { try FileManager.default.removeItem(at: dir) }
}

private let render = """
    North [01] [POLICY-NAME::a::IN]:
      Total: 1 KB
    North [01] [POLICY-NAME::a::OUT]:
    DIRECT [POLICY-NAME::b::IN]:
    Ambiguous [POLICY-NAME::c::OUT]:
    Mismatch [POLICY-NAME::d::OUT]:
    """
private let raw = """
    {"result":{
    "POLICY-NAME::a::IN":{"displayName":"North [01]","total":9007199254740993},
    "POLICY-NAME::a::OUT":{"total":23},
    "POLICY-NAME::b::IN":{"displayName":"DIRECT","total":11},
    "POLICY-NAME::c::OUT":{"displayName":"Ambiguous","total":4},
    "POLICY-NAME::d::OUT":{"displayName":"Different","total":7},
    "POLICY-NAME::unmapped::IN":{"total":17}
    }}
    """
private let groups = """
    {"map":{
      "Outer":[{"name":"Inner","isGroup":true},{"name":"DIRECT","isGroup":false}],
      "Inner":[{"name":"Outer","isGroup":true},{"name":"North [01]","isGroup":false,"lineHash":"hash1"},
               {"name":"Ambiguous","isGroup":false,"lineHash":"a"}],
      "Other":[{"name":"Ambiguous","isGroup":false,"lineHash":"b"},{"name":"Test only","isGroup":false},
               {"name":"Outer","isGroup":false}]
    }}
    """

@Test func joinsDirectionKeysAndFlattensNestedGroups() async throws {
    let f = try Fixture("""
    case "$*" in
    '--raw dump traffic-stat POLICY-NAME::') echo '\(raw)' ;;
    'dump traffic-stat POLICY-NAME::') echo '\(render)' ;;
    '--raw dump policy-group-sub-policies') echo '\(groups)' ;;
    *) exit 17 ;;
    esac
    """)
    defer { try? f.cleanup() }
    let sample = try await SurgeClient(executable: f.executable).sample()
    #expect(Set(sample.nodes.map(\.name)) == ["North [01]", "Test only"])
    let policy = try #require(sample.nodes.first { $0.name == "North [01]" })
    #expect(policy.id == opaqueID("North [01]"))
    #expect(policy.groups == [opaqueID("Outer"): "Outer", opaqueID("Inner"): "Inner"])
    #expect(sample.counters.values.map(\.total).sorted() == [23, 9_007_199_254_740_993])
    #expect(sample.counters.values.allSatisfy { $0.nodeID == policy.id })
    #expect(sample.counters.keys.allSatisfy { $0.count == 64 && !$0.contains("POLICY") })
    #expect(sample.unknown == 3)
}

@Test func emptyStatisticsRequireExplicitEmptyDictionary() async throws {
    let f = try Fixture("""
    case "$*" in
    '--raw dump traffic-stat POLICY-NAME::') echo '{"result":{}}' ;;
    'dump traffic-stat POLICY-NAME::') exit 0 ;;
    '--raw dump policy-group-sub-policies') echo '{"map":{}}' ;;
    *) exit 17 ;;
    esac
    """)
    defer { try? f.cleanup() }
    let sample = try await SurgeClient(executable: f.executable).sample()
    #expect(sample.counters.isEmpty)
    #expect(sample.nodes.isEmpty)
}

@Test(arguments: ["", "{}", "bad-data", #"{"result":[]}"#,
    #"{"result":{"POLICY-NAME::bad::OUT":{"total":-1}}}"#,
    #"{"result":{"POLICY-NAME::bad::OUT":{"total":true}}}"#,
    #"{"result":{"POLICY-NAME::bad::OUT":{"total":"0"}}}"#,
    #"{"result":{"POLICY-NAME::bad::OUT":{"total":1.2}}}"#,
    #"{"error":1,"result":{}}"#])
func rejectsInvalidSnapshots(_ payload: String) async throws {
    let f = try Fixture("echo '\(payload)'")
    defer { try? f.cleanup() }
    await #expect(throws: SurgeError.self) { try await SurgeClient(executable: f.executable).sample() }
}

@Test func refreshMappingOnlyOnDemand() async throws {
    let f = try Fixture("""
    case "$*" in
    '--raw dump traffic-stat POLICY-NAME::')
      if [ ! -f "$0.first" ]; then
        touch "$0.first"
        echo '{"result":{"POLICY-NAME::1::OUT":{"total":3}}}'
      else
        echo '{"result":{"POLICY-NAME::1::OUT":{"total":4},"POLICY-NAME::2::OUT":{"total":2}}}'
      fi
      echo raw >> "$0.calls" ;;
    'dump traffic-stat POLICY-NAME::')
      echo 'A [POLICY-NAME::1::OUT]:'
      echo 'B [POLICY-NAME::2::OUT]:'
      echo names >> "$0.calls" ;;
    '--raw dump policy-group-sub-policies')
      echo '{"map":{}}' ;;
    *) exit 99 ;;
    esac
    """)
    defer { try? f.cleanup() }
    let client = SurgeClient(executable: f.executable)
    let a = try await client.sample()
    let b = try await client.sample()
    let c = try await client.sample()
    #expect(a.counters.count == 1)
    #expect(b.counters.count == 2 && c.counters == b.counters)
    let lines = try String(contentsOf: f.executable.appendingPathExtension("calls"), encoding: .utf8)
        .split(separator: "\n")
    #expect(lines.filter { $0 == "raw" }.count == 3)
    #expect(lines.filter { $0 == "names" }.count <= 2)
}

private let traffic = """
{"connector":{"DIRECT":{"inCurrentSpeed":9999999,"outCurrentSpeed":20},"Test":{"in":780,"out":720,"inCurrentSpeed":2.5,"outCurrentSpeed":3}},"interface":{"total":{"inCurrentSpeed":1000000}}}
"""

@Test func speedSnapshotIgnoresDirectInterfacesAndCounters() async throws {
    let fixture = try Fixture("echo '\(traffic)'")
    defer { try? fixture.cleanup() }
    let speeds = try await SurgeClient(executable: fixture.executable).speeds()
    #expect(speeds == [opaqueID("Test"): 5.5])
}

@Test func watchCombinesChunksSkipsAckAndDrainsDiagnostics() async throws {
    let f = try Fixture("""
    [ "$*" = '--raw watch traffic' ] || exit 1
    echo '{"result":"subscribed"}'
    /bin/dd if=/dev/zero bs=65536 count=16 >&2 2>/dev/null
    printf '%s' '\(traffic.prefix(12))'
    /bin/sleep 0.03
    printf '%s\r\n' '\(traffic.dropFirst(12))'
    echo '{"connector":{}}'
    """)
    defer { try? f.cleanup() }
    let (frames, sink) = AsyncStream<[String:Double]>.makeStream()
    let client = SurgeClient(executable: f.executable)
    try await client.watch { sink.yield($0) }
    sink.finish()
    var values = [[String:Double]]()
    for await value in frames { values.append(value) }
    #expect(values == [[opaqueID("Test"): 5.5], [:]])
}

@Test func watchBadOrOversizedFramesThrow() async throws {
    for command in ["echo '{'","echo '{\"connector\":{\"x\":{}}}'", "/bin/dd if=/dev/zero bs=65536 count=40 2>/dev/null"] {
        let f = try Fixture(command)
        defer { try? f.cleanup() }
        await #expect(throws: SurgeError.incompatible) {
            try await SurgeClient(executable: f.executable).watch { _ in Issue.record("unexpected sample") }
        }
    }
}

@Test func offlineAndMissingAreDistinct() async throws {
    let f = try Fixture("echo 'do not send to UI' >&2; exit 22")
    defer { try? f.cleanup() }
    await #expect(throws: SurgeError.command) { try await SurgeClient(executable: f.executable).speeds() }
    await #expect(throws: SurgeError.unavailable) {
        try await SurgeClient(executable: f.dir.appendingPathComponent("missing")).sample()
    }
}

@Test func hangsAndCancellationReapChild() async throws {
    for cancel in [true, false] {
        let f = try Fixture("""
        trap '' TERM
        echo "$$" > "$0.partial"
        mv "$0.partial" "$0.pid"
        exec /bin/sleep 10
        """)
        defer { try? f.cleanup() }
        let client = SurgeClient(executable: f.executable, timeout: cancel ? 6 : 1.5)
        let task = Task { try await client.watch { _ in } }
        let file = f.executable.appendingPathExtension("pid")
        for _ in 0..<400 where !FileManager.default.fileExists(atPath: file.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        if cancel {
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
        } else {
            await #expect(throws: SurgeError.timeout) { try await task.value }
        }
        let pid = try #require(Int32(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(pid, 0) == -1)
    }
}

@Test func catalogLineHashInvalidatesReusedDirectionKey() async throws {
    let f = try Fixture("""
    case "$*" in
    '--raw dump traffic-stat POLICY-NAME::')
      echo '{"result":{"POLICY-NAME::token::IN":{"displayName":"Alpha","total":20}}}' ;;
    'dump traffic-stat POLICY-NAME::')
      echo 'Alpha [POLICY-NAME::token::IN]:' ;;
    '--raw dump policy-group-sub-policies')
      if [ -f "$0.new" ]; then version="v2"; else version="v1"; fi
      printf '{"map":{"Group":[{"name":"Alpha","isGroup":false,"lineHash":"%s"}]}}' "$version" ;;
    *) exit 99 ;;
    esac
    """)
    defer { try? f.cleanup() }
    let first = try await SurgeClient(executable: f.executable).sample()
    try Data().write(to: f.executable.appendingPathExtension("new"))
    let next = try await SurgeClient(executable: f.executable).sample()
    #expect(first.nodes == next.nodes)
    #expect(first.counters.count == 1)
    #expect(next.counters.count == 1)
    #expect(first.counters.keys != next.counters.keys)
}

@Test func errorCannotMasqueradeAsSpeedOrGroupSuccess() async throws {
    let f = try Fixture("""
    case "$*" in
    '--raw dump traffic') echo '{"error":"offline","connector":{}}' ;;
    '--raw dump traffic-stat POLICY-NAME::') echo '{"result":{}}' ;;
    'dump traffic-stat POLICY-NAME::') exit 0 ;;
    '--raw dump policy-group-sub-policies') echo '{"error":"offline","map":{}}' ;;
    *) exit 99 ;;
    esac
    """)
    defer { try? f.cleanup() }
    let client = SurgeClient(executable: f.executable)
    await #expect(throws: SurgeError.offline) { try await client.speeds() }
    await #expect(throws: SurgeError.offline) { try await client.sample() }
}

@Test func timeoutAlsoCoversClosedPipeBeforeProcessExit() async throws {
    let f = try Fixture("exec 1>&-; exec /bin/sleep 10")
    defer { try? f.cleanup() }
    let client = SurgeClient(executable: f.executable, timeout: 0.25)
    await #expect(throws: SurgeError.timeout) { try await client.speeds() }
}

@Test func cancellationWakesIdleLongRunningWatch() async throws {
    let f = try Fixture("""
    echo '{"connector":{}}'
    exec /bin/sleep 8
    """)
    defer { try? f.cleanup() }
    let (started, sink) = AsyncStream<Void>.makeStream()
    let task = Task {
        defer { sink.finish() }
        try await SurgeClient(executable: f.executable).watch { _ in sink.yield(()) }
    }
    for await _ in started { break }
    try await Task.sleep(for: .milliseconds(100))
    let start = ContinuousClock.now
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(start.duration(to: .now) < .seconds(2))
}

@Test func installationChecksAreLocalAndOrdered() throws {
    let f = try Fixture("exit 99")
    defer { try? f.cleanup() }
    let fm = FileManager.default
    func install(_ name: String, _ version: String, id: String = "com.nssurge.surge-mac") throws -> URL {
        let app = f.dir.appendingPathComponent(name + ".app")
        try fm.createDirectory(at: app.appendingPathComponent("Contents/Applications"), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(["CFBundleIdentifier": id, "CFBundleShortVersionString": version])
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        return app
    }
    let other = try install("Other", "6.13.1", id: "other")
    let old = try install("Old", "6.10.9")
    let current = try install("Moved", "6.11.0")
    let unknown = try install("Unknown", "private")
    func resolve(_ apps: [URL], _ running: [URL] = [], importing: Bool = true) throws -> URL {
        try CLIProcess.resolve(installed: apps, running: running, importing: importing, requireRunning: true)
    }
    #expect(throws: SurgeError.notFound) { try resolve([other]) }
    #expect(throws: SurgeError.multiple) { try resolve([current, old]) }
    #expect(throws: SurgeError.multiple) { try resolve([], [old, current]) }
    #expect(throws: SurgeError.missing) { try resolve([old]) }
    for app in [old, current, unknown] {
        let tool = app.appendingPathComponent("Contents/Applications/surge-cli")
        try Data().write(to: tool)
        #expect(throws: SurgeError.unavailable) { try resolve([app]) }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        #expect(try resolve([other, old, current], [app, app], importing: false) == tool)
    }
    #expect(throws: SurgeError.old("6.10.9")) { try resolve([old]) }
    #expect(throws: SurgeError.stopped) { try resolve([current, current]) }
    let symlink = f.dir.appendingPathComponent("Alias.app")
    try fm.createSymbolicLink(at: symlink, withDestinationURL: current)
    #expect(try CLIProcess.resolve(installed: [symlink, current], running: [], importing: true,
                                   requireRunning: false).lastPathComponent == "surge-cli")
    #expect(try resolve([], [unknown]).lastPathComponent == "surge-cli")
    #expect(try resolve([old], [current]).lastPathComponent == "surge-cli")
}
