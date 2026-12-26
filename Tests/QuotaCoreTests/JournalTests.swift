import Foundation
import XCTest
@testable import QuotaCore

@MainActor
final class JournalTests: XCTestCase {
    func testRequestStartedBeforeCalibrationCannotCommitAfterIt() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        let journal = try Journal(file: file)
        var plan = Plan()
        plan.name = "Solo"
        plan.prefixes = ["Red"]
        plan.quota = 1000
        let t = Date(timeIntervalSince1970: 1_722_030_000)
        let node = Node(id: opaqueID("Red 01"), name: "Red 01")
        func input(_ total: Int64, _ offset: TimeInterval) -> Sample {
            Sample(date: t.addingTimeInterval(offset), nodes: [node], counters: ["k": Counter(nodeID: node.id, total: total)])
        }
        let before = await journal.current()
        let changed = try await journal.edit(.save(plan, 300, input(60, 0)), now: t)
        let late = try await journal.record(input(98, 1), revision: before.revision, boundary: nil)
        XCTAssertNil(late)
        let result = try await journal.record(input(64, 2), revision: changed.revision, boundary: nil)
        XCTAssertEqual(result?.state.ledger.accounts[plan.id]?.used, 304)
        try await journal.flush()
        let loaded = try file.load()
        XCTAssertEqual(loaded.ledger.accounts[plan.id]?.used, 304)
        let json = try String(contentsOf: dir.appendingPathComponent("state.json"), encoding: .utf8)
        XCTAssertFalse(json.contains(node.name))
    }

    func testFailedSettingsMutationDoesNotChangeStoredOrder() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        let journal = try Journal(file: file)
        do {
            _ = try await journal.edit(.order([UUID()]), now: Date())
            XCTFail("invalid order accepted")
        } catch {}
        let snapshot = await journal.current()
        XCTAssertTrue(snapshot.state.ledger.plans.isEmpty)
        XCTAssertEqual(snapshot.revision, 0)
    }
}

extension JournalTests {
    func testFailedQuotaEditCannotResurrectUnobservedExcess() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        let journal = try Journal(file: file)
        var p = Plan()
        p.name = "Sea"
        p.quota = 100
        p.prefixes = ["Sea"]
        let now = Date(timeIntervalSince1970: 1_722_030_000)
        let n = Node(id: "A", name: "Sea 2")
        func reading(_ value: Int64, _ t: TimeInterval) -> Sample {
            Sample(date: now.addingTimeInterval(t), nodes: [n], counters: ["in":Counter(nodeID: n.id, total: value)])
        }
        let base = try await journal.edit(.save(p, 100, reading(1000, 0)), now: now)
        let stamp = EditStamp(plan: p, version: try XCTUnwrap(base.editVersions[p.id]), now: now)
        p.quota = 150
        do {
            _ = try await journal.edit(.save(p, nil, nil), now: now, stamp: stamp)
            XCTFail("Raising the limit without a fresh baseline can overcharge the user")
        } catch {}
        XCTAssertEqual(try file.load().ledger.plans.first?.quota, 100)
        let updated = try await journal.edit(.save(p, nil, reading(1020, 1)), now: now.addingTimeInterval(1), stamp: stamp)
        let result = try await journal.record(reading(1023, 2), revision: updated.revision, boundary: nil)
        XCTAssertEqual(result?.state.ledger.accounts[p.id]?.used, 103)
    }
}

extension JournalTests {
    func testFirstRunThroughReorderDeletionDiskRecoveryAndRestart() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date(timeIntervalSince1970: 1_722_030_000)
        var plans = ["Sun", "Snow", "Rain", "Wind"].map { name in
            var p = Plan()
            p.name = name
            p.quota = 100
            p.prefixes = [name]
            return p
        }
        let node = Node(id: "k", name: "Sun 01")
        func read(_ t: Double, _ value: Int64) -> Sample {
            Sample(date: now.addingTimeInterval(t), nodes: [node], counters: ["in": Counter(nodeID: "k", total: value)])
        }
        let file = try StateFile(directory: dir)
        let journal = try Journal(file: file)
        let start = await journal.current()
        XCTAssertTrue(start.state.ledger.plans.isEmpty)
        let saved = try await journal.edit(.save(plans[0], nil, nil), now: now)
        XCTAssertEqual(saved.state.ledger.accounts[plans[0].id]?.calibrated, false)
        let initial = EditStamp(plan: plans[0], version: try XCTUnwrap(saved.editVersions[plans[0].id]), now: now)
        let measured = try await journal.edit(.save(plans[0], 80, read(0, 700)), now: now, stamp: initial)
        for next in plans.dropFirst() {
            _ = try await journal.edit(.save(next, nil, read(1, 701)), now: now.addingTimeInterval(1))
        }
        let ids = plans.reversed().map(\.id)
        let ordered = try await journal.edit(.order(ids), now: now)
        XCTAssertEqual(QuotaText.visible(ordered.state.ledger.plans).map(\.id), Array(ids.prefix(3)))
        _ = try await journal.edit(.delete(plans[2].id), now: now)
        let stamp = EditStamp(plan: plans[0], version: try XCTUnwrap(measured.editVersions[plans[0].id]), now: now)
        plans[0].quota = 120
        _ = try await journal.edit(.save(plans[0], nil, read(2, 702)), now: now.addingTimeInterval(2), stamp: stamp)
        // A blocked publish must leave both the in-memory version and the previous file intact.
        let state = dir.appendingPathComponent("state.json")
        let backup = dir.appendingPathComponent("backup")
        try FileManager.default.linkItem(at: state, to: backup)
        do {
            _ = try await journal.edit(.delete(plans[0].id), now: now)
            XCTFail("write to multiply linked state succeeded")
        } catch StorageError.writeFailed {}
        let held = await journal.current()
        XCTAssertEqual(held.state.ledger.accounts[plans[0].id]?.used, 82)
        try FileManager.default.removeItem(at: backup)
        let reopened = try Journal(file: file)
        let restored = await reopened.current()
        XCTAssertEqual(restored.state.ledger.plans.map(\.name), ["Wind", "Snow", "Sun"])
        let next = try await reopened.record(read(3, 705), revision: restored.revision, boundary: nil)
        XCTAssertEqual(next?.state.ledger.accounts[plans[0].id]?.used, 85)
    }
}

extension JournalTests {
    func testDraftSurvivesSamplesButNotEditsDeletionOrRollover() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let journal = try Journal(file: StateFile(directory: dir))
        var plan = Plan()
        plan.name = "Pool"
        plan.quota = 100
        let t = Date(timeIntervalSince1970: 1_705_320_000)
        func read(_ time: Date) -> Sample { Sample(date: time, nodes: [], counters: [:]) }
        let first = try await journal.edit(.save(plan, 18, read(t)), now: t)
        let stamp = EditStamp(plan: plan, version: try XCTUnwrap(first.editVersions[plan.id]), now: t)
        let later = t.addingTimeInterval(10)
        _ = try await journal.record(read(later), revision: first.revision, boundary: nil)
        let change = Edit.save(plan, 60, read(later))
        let saved = try await journal.edit(change, now: later, stamp: stamp)
        do {
            _ = try await journal.edit(change, now: later, stamp: stamp)
            XCTFail("replay")
        } catch LedgerError.staleEdit {}
        let current = EditStamp(plan: plan, version: try XCTUnwrap(saved.editVersions[plan.id]), now: later)
        let boundary = Cycle(plan: plan, at: t).end
        do {
            _ = try await journal.edit(.save(plan, 50, read(boundary)), now: boundary, stamp: current)
            XCTFail("cross-period draft")
        } catch LedgerError.staleEdit {}
        _ = try await journal.edit(.delete(plan.id), now: later)
        do {
            _ = try await journal.edit(change, now: later, stamp: current)
            XCTFail("resurrected a deleted plan")
        } catch LedgerError.staleEdit {}
        let final = await journal.current()
        XCTAssertTrue(final.state.ledger.plans.isEmpty)
    }
}
