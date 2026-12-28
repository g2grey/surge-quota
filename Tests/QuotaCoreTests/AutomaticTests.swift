import Foundation
import XCTest
@testable import QuotaCore

final class AutomaticTests: XCTestCase {
    func testByteRulesAndExhaustion() {
        let rules = AdjustmentRules(quota: 500_000_000_099)
        XCTAssertEqual(rules.limit, 5_000_000_000)
        XCTAssertEqual(rules.ignore, 10_000_000)
        let local: Int64 = 6_000_000_000
        for delta: Int64 in [-10_000_000, -1, 0, 9_999_999, 10_000_000] {
            XCTAssertEqual(rules.compare(local, local + delta), .ignore)
        }
        for delta: Int64 in [10_000_001, 2_000_000_000, rules.limit - 1, rules.limit] {
            XCTAssertEqual(rules.compare(local, local + delta), .increase(delta))
            XCTAssertEqual(rules.compare(local, local - delta), .review)
        }
        XCTAssertEqual(rules.compare(local, local + rules.limit + 1), .review)
        XCTAssertEqual(rules.compare(local, local + rules.limit, suspicious: true), .review)
        XCTAssertEqual(rules.compare(rules.quota - 1, rules.quota), .review)
        XCTAssertEqual(rules.compare(rules.quota, rules.quota - 1), .review)
        XCTAssertEqual(rules.compare(rules.quota, rules.quota), .ignore)
        let tiny = AdjustmentRules(quota: 999)
        XCTAssertEqual(tiny.ignore, 9)
        XCTAssertEqual(tiny.compare(0, 9), .ignore)
        XCTAssertEqual(tiny.compare(0, 10), .review)
    }

    func testEventTimeNotDiscoveryTime() {
        for zone in ["Asia/Shanghai", "America/New_York"] {
            for fixed in [nil, FixedReset(days: 30, year: 2026, month: 3, day: 8)] {
                var plan = Plan()
                plan.timeZone = zone
                plan.fixedReset = fixed
                plan.day = 8
                let cycle = Cycle(plan: plan, at: Date(timeIntervalSince1970: 1_773_000_000))
                let now = cycle.start.addingTimeInterval(7200)
                for seconds: Double in [-1, 0, 3599, 3600, 3601, 7200, 7201] {
                    let time = cycle.start.addingTimeInterval(seconds)
                    XCTAssertEqual(AdjustmentRules.eligible(time, cycle: cycle, now: now, calibrated: nil),
                                   seconds > 3600 && seconds <= 7200)
                    XCTAssertFalse(AdjustmentRules.eligible(time, cycle: cycle, now: now, calibrated: now))
                }
                XCTAssertFalse(AdjustmentRules.eligible(cycle.end, cycle: cycle, now: cycle.end, calibrated: nil))
            }
        }
    }
}

extension AutomaticTests {
    @MainActor func testAuthorityIsBoundAndAttemptsSurviveRestartAndToggle() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        var journal = try Journal(file: file)
        var p = Plan()
        p.name = "Lake"
        p.timeZone = "Asia/Shanghai"
        p.groupIDs = ["g"]
        p.quota = 500_000_000_000
        let t = Date(timeIntervalSince1970: 1_775_000_000)
        let sample = Sample(date: t, nodes: [Node(id: "n", name: "N", groups: ["g":"G"])], counters: [:])
        let saved = try await journal.edit(.save(p, 0, sample), now: t)
        var stamp = EditStamp(plan: p, version: 1, now: t)
        XCTAssertNil(saved.state.ledger.accounts[p.id]?.grant)
        let resource = opaqueID("synthetic")
        let grant = AutoGrant(resource: resource, groups: p.groupIDs)
        _ = try await journal.edit(.authorize(p.id, grant, t), now: t, stamp: stamp)
        let first = t.addingTimeInterval(1)
        func attempt(_ grant: AutoGrant, _ update: Date, _ now: Date) async throws -> Bool {
            try await journal.reserve(id: p.id, grant: grant, update: update, now: now, stamp: stamp)
        }
        let initial = try await attempt(grant, t, t)
        let once = try await attempt(grant, first, first)
        XCTAssertFalse(initial)
        XCTAssertTrue(once)
        journal = try Journal(file: file)
        stamp = EditStamp(plan: p, version: 0, now: t)
        let rate = try await attempt(grant, t.addingTimeInterval(10), t.addingTimeInterval(10))
        XCTAssertFalse(rate)
        let later = t.addingTimeInterval(90_000)
        let duplicate = try await attempt(grant, t.addingTimeInterval(10), later)
        XCTAssertFalse(duplicate)
        _ = try await journal.edit(.authorize(p.id, nil, nil), now: first)
        let next = AutoGrant(resource: resource, groups: p.groupIDs)
        _ = try await journal.edit(.authorize(p.id, next, first), now: first, stamp: stamp)
        let replay = try await attempt(next, t.addingTimeInterval(11), t.addingTimeInterval(11))
        XCTAssertFalse(replay)
        let new = try await attempt(next, later, later)
        XCTAssertTrue(new)
        let side = dir.appendingPathComponent("auto-calibration.json")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: side.path)[.posixPermissions] as? Int, 0o600)
        try Data("{}".utf8).write(to: side)
        do { _ = try await attempt(next, later.addingTimeInterval(1), later.addingTimeInterval(1)); XCTFail() } catch {}
        p.prefixes = ["Mix"]
        _ = try await journal.edit(.save(p, nil, sample), now: t, stamp: stamp)
        XCTAssertNil(try file.load().ledger.accounts[p.id]?.grant)
    }
}

extension AutomaticTests {
    @MainActor func testAdjustmentKeepsConcurrentSamplesAndRejectsStaleResults() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        let journal = try Journal(file: file)
        var p = Plan()
        p.name = "Lake"
        p.timeZone = "Asia/Shanghai"
        p.quota = 500_000_000_000
        p.groupIDs = ["g"]
        let t = Date(timeIntervalSince1970: 1_775_000_000)
        func sample(_ n: Int64) -> Sample {
            Sample(date: t.addingTimeInterval(Double(n)), nodes: [Node(id:"n",name:"N",groups:["g":"G"])],
                   counters: ["k":Counter(nodeID:"n",total:n)])
        }
        _ = try await journal.edit(.save(p, 0, sample(0)), now: t)
        let stamp = EditStamp(plan: p, version: 1, now: t)
        let grant = AutoGrant(resource: opaqueID("url"), groups: ["g"])
        var snap = try await journal.edit(.authorize(p.id, grant, t), now: t, stamp: stamp)
        let event = sample(1).date
        let reserved = try await journal.reserve(id: p.id, grant: grant, update: event, now: event, stamp: stamp)
        XCTAssertTrue(reserved)
        for n in 2...30 {
            let recorded = try await journal.record(sample(Int64(n)), revision: snap.revision, boundary: nil)
            snap = try XCTUnwrap(recorded)
        }
        func change(_ n: Int64) -> Edit {
            .automatic(AutomaticReading(id: p.id, grant: grant, update: event, anchor: sample(2), expiry: nil,
                                        local: 2, provider: 20_000_002, advanced: 20_000_000 + n, sample: sample(n)))
        }
        let now = sample(31).date
        do { _ = try await journal.edit(change(25), now: now, stamp: stamp); XCTFail() } catch {}
        let fm = FileManager.default
        let original = dir.appendingPathComponent("state.json")
        let backup = dir.appendingPathComponent("backup")
        try fm.moveItem(at: original, to: backup)
        try fm.createDirectory(at: original, withIntermediateDirectories: false)
        do { _ = try await journal.edit(change(31), now: now, stamp: stamp); XCTFail() } catch {}
        let unchanged = await journal.current()
        XCTAssertNil(unchanged.state.ledger.accounts[p.id]?.adjustedAt)
        XCTAssertEqual(unchanged.state.ledger.accounts[p.id]?.used, 30)
        try fm.removeItem(at: original)
        try fm.moveItem(at: backup, to: original)
        let saved = try await journal.edit(change(31), now: now, stamp: stamp)
        XCTAssertEqual(saved.state.ledger.accounts[p.id]?.used, 20_000_031)
        XCTAssertTrue(saved.notices.isEmpty)
        do { _ = try await journal.edit(change(31), now: now, stamp: stamp); XCTFail() } catch {}
        let final = try await journal.record(sample(32), revision: saved.revision, boundary: nil)
        XCTAssertEqual(final?.state.ledger.accounts[p.id]?.used, 20_000_032)
    }
}

extension AutomaticTests {
    @MainActor func testProtectedEventsAndRateLimitAcrossReset() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        let journal = try Journal(file: file)
        var plan = Plan()
        plan.name = "Synthetic"
        plan.groupIDs = ["g"]
        plan.quota = 100_000_000_000
        plan.timeZone = "UTC"
        let edge = Cycle(plan: plan, at: Date(timeIntervalSince1970: 1_775_000_000)).end
        func time(_ n: Double) -> Date { edge.addingTimeInterval(n) }
        func sample(_ n: Double) -> Sample {
            Sample(date: time(n), nodes: [Node(id:"n", name:"Node", groups:["g":"Group"])], counters: [:])
        }
        _ = try await journal.edit(.save(plan, 123, sample(-4000)), now: time(-4000))
        let grant = AutoGrant(resource: opaqueID("resource"), groups: ["g"])
        let before = EditStamp(plan: plan, version: 1, now: time(-4000))
        let snapshot = try await journal.edit(.authorize(plan.id, grant, time(-3000)), now: time(-3000), stamp: before)
        let first = try await journal.reserve(id: plan.id, grant: grant, update: time(-2000), now: time(-2000), stamp: before)
        XCTAssertTrue(first)
        let next = try await journal.record(sample(1), revision: snapshot.revision, boundary: edge)
        XCTAssertEqual(next?.state.ledger.accounts[plan.id]?.grant, grant)
        let after = EditStamp(plan: plan, version: 1, now: time(100))
        for seconds: Double in [-1, 3599, 3600, 3601, 84399] {
            let result = try await journal.reserve(id: plan.id, grant: grant, update: time(seconds), now: time(86_400), stamp: after)
            XCTAssertFalse(result)
        }
        let allowed = try await journal.reserve(id: plan.id, grant: grant, update: time(84_400), now: time(86_400), stamp: after)
        XCTAssertTrue(allowed)
        let rollback = try await journal.reserve(id: plan.id, grant: grant, update: time(84_401), now: time(84_402), stamp: after)
        XCTAssertFalse(rollback)
        let side = dir.appendingPathComponent("auto-calibration.json")
        let data = try Data(contentsOf: side)
        let stale = String(decoding: data, as: UTF8.self).replacingOccurrences(of: grant.token.uuidString, with: UUID().uuidString)
        try Data(stale.utf8).write(to: side)
        do {
            _ = try await journal.reserve(id: plan.id, grant: grant, update: time(200_000), now: time(200_000), stamp: after)
            XCTFail("Mismatched cursor must block requests")
        } catch {}
        try FileManager.default.removeItem(at: side)
        do {
            _ = try await journal.reserve(id: plan.id, grant: grant, update: time(200_000), now: time(200_000), stamp: after)
            XCTFail("Missing cursor must block requests")
        } catch {}
        _ = try await journal.edit(.delete(plan.id), now: time(200_000))
        try data.write(to: side)
        let staleGrant = try await journal.reserve(id: plan.id, grant: grant, update: time(200_000), now: time(200_000), stamp: after)
        XCTAssertFalse(staleGrant)
    }
}

extension AutomaticTests {
    @MainActor func testAnotherPlansConsentCannotReleaseALateUpdate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try StateFile(directory: directory)
        var journal = try Journal(file: file)
        let start = Date(timeIntervalSince1970: 1_776_000_000)
        func time(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        func add(_ name: String, at now: Date) async throws -> (Plan, AutoGrant) {
            var plan = Plan()
            plan.name = name
            plan.timeZone = "UTC"
            plan.groupIDs = [name]
            plan.quota = 500_000_000_000
            let sample = Sample(date: now, nodes: [], counters: [:])
            let saved = try await journal.edit(.save(plan, 0, sample), now: now)
            let stamp = EditStamp(plan: plan, version: saved.revision, now: now)
            let grant = AutoGrant(resource: opaqueID(name), groups: plan.groupIDs)
            _ = try await journal.edit(.authorize(plan.id, grant, now), now: now, stamp: stamp)
            return (plan, grant)
        }
        let (first, grant) = try await add("A", at: start)
        let reserved = try await journal.reserve(id: first.id, grant: grant, update: time(1), now: time(61),
                                                 stamp: EditStamp(plan: first, version: 1, now: start))
        XCTAssertTrue(reserved) // Reserve even if the process stops before receiving a response.
        let (second, _) = try await add("B", at: time(86_500))
        _ = try await journal.edit(.authorize(second.id, nil, nil), now: time(86_501))
        journal = try Journal(file: file)
        let stamp = EditStamp(plan: first, version: 0, now: time(86_502))
        for event: Double in [86_401, 86_401, 86_460, 86_461] {
            let result = try await journal.reserve(id: first.id, grant: grant, update: time(event),
                                                   now: time(86_502), stamp: stamp)
            XCTAssertEqual(result, event == 86_461)
        }
        _ = try await journal.edit(.delete(first.id), now: time(200_000))
        let side = try String(contentsOf: directory.appendingPathComponent("auto-calibration.json"), encoding: .utf8)
        XCTAssertFalse(side.contains(grant.resource))
    }
}

extension AutomaticTests {
    @MainActor func testInterruptedAuthorizationCannotEnableOrReplay() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try StateFile(directory: directory)
        var journal = try Journal(file: file)
        var plan = Plan()
        plan.name = "Synthetic"
        plan.groupIDs = ["g"]
        plan.quota = 500_000_000_000
        let now = Date(timeIntervalSince1970: 1_775_000_000)
        let sample = Sample(date: now, nodes: [], counters: [:])
        _ = try await journal.edit(.save(plan, 0, sample), now: now)
        let grant = AutoGrant(resource: opaqueID("resource"), groups: plan.groupIDs)
        try await journal.establish(grant, baseline: now, now: now)
        journal = try Journal(file: file)
        let stamp = EditStamp(plan: plan, version: 0, now: now)
        let next = now.addingTimeInterval(1)
        let leaked = try await journal.reserve(id: plan.id, grant: grant, update: next, now: next, stamp: stamp)
        XCTAssertFalse(leaked)
        XCTAssertNil(try file.load().ledger.accounts[plan.id]?.grant)
        let fresh = AutoGrant(resource: grant.resource, groups: plan.groupIDs)
        _ = try await journal.edit(.authorize(plan.id, fresh, next), now: next, stamp: stamp)
        let replay = try await journal.reserve(id: plan.id, grant: fresh, update: next, now: next, stamp: stamp)
        XCTAssertFalse(replay)
        let later = next.addingTimeInterval(1)
        let allowed = try await journal.reserve(id: plan.id, grant: fresh, update: later, now: later, stamp: stamp)
        XCTAssertTrue(allowed)
    }

    func testPriorCycleRepeatAndPostResponseExhaustionStayForReview() throws {
        var plan = Plan()
        plan.name = "Synthetic"
        plan.quota = 500_000_000_000
        plan.timeZone = "UTC"
        plan.groupIDs = ["g"]
        let grant = AutoGrant(resource: opaqueID("source"), groups: plan.groupIDs)
        var ledger = Ledger()
        let edge = Cycle(plan: plan, at: Date(timeIntervalSince1970: 1_775_000_000)).end
        func sample(_ offset: Double, _ bytes: Int64) -> Sample {
            Sample(date: edge.addingTimeInterval(offset), nodes: [Node(id:"n", name:"N", groups:["g":"G"])],
                   counters: ["k":Counter(nodeID:"n",total:bytes)])
        }
        let previous = sample(-100, 0)
        try ledger.save(plan, used: 100_000_000, sample: previous, now: previous.date)
        try ledger.authorize(plan.id, grant: grant)
        _ = try ledger.ingest(sample(1, 0), boundary: edge)
        for (provider, delta) in [(Int64(100_000_000), Int64(0)), (50_000_000, plan.quota - 50_000_000)] {
            let latest = sample(5000, delta)
            let reading = AutomaticReading(id: plan.id, grant: grant, update: sample(4000, 0).date,
                                           anchor: sample(4500, 0), expiry: nil, local: 0,
                                           provider: provider, advanced: provider + delta, sample: latest)
            XCTAssertEqual(try ledger.finishAutomatic(reading, now: latest.date), .review)
            XCTAssertNil(ledger.accounts[plan.id]?.adjustment)
            XCTAssertEqual(ledger.accounts[plan.id]?.used, 0)
        }
    }
}
