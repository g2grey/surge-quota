import Foundation
import XCTest
@testable import QuotaCore

@MainActor
final class ImportTests: XCTestCase {
    func testNameOnlyImportNeedsConfirmationBeforeCommittingAnyRows() throws {
        let stamp = Date(timeIntervalSince1970: 1_732_000_000)
        let sample = Sample(date: stamp, nodes: [Node(id: "n", name: "East")],
                            counters: ["in": Counter(nodeID: "n", total: 300)])
        var plan = Plan()
        plan.name = "Pool"
        plan.quota = 100
        plan.nodeIDs = ["n"]
        var ledger = Ledger()
        XCTAssertThrowsError(try ledger.addPlans([ImportSelection(plan: plan, used: 10)],
                                                 sample: sample, now: stamp, reminders: Reminders())) { error in
            XCTAssertEqual(error as? ImportError, .mismatch)
        }
        XCTAssertTrue(ledger.plans.isEmpty)
        let item = ImportSelection(plan: plan, used: 10, confirmedNameMatch: true)
        _ = try ledger.addPlans([item], sample: sample, now: stamp, reminders: Reminders())
        var next = sample
        next.date.addTimeInterval(1)
        next.counters["in"]?.total += 5
        try ledger.ingest(next)
        XCTAssertEqual(ledger.accounts[plan.id]?.used, 15)
    }

    func testBatchIsAtomicCalibratesOnceAndCannotStealNodes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try StateFile(directory: root)
        let journal = try Journal(file: file)
        var one = Plan()
        one.name = "Sea"
        one.quota = 100
        one.groupIDs = ["A"]
        var two = Plan()
        two.name = "Hill"
        two.quota = 200
        two.nodeIDs = ["b"]
        let stamp = Date(timeIntervalSince1970: 1_732_000_000)
        let nodes = [Node(id: "a", name: "First", groups: ["A": "Sea"]), Node(id: "b", name: "Second")]
        let sample = Sample(date: stamp, nodes: nodes, counters: ["key": Counter(nodeID: "a", total: 999)])
        let first = ImportSelection(plan: one, used: 25)
        do {
            _ = try await journal.edit(.addPlans([first, ImportSelection(plan: two, used: 300, confirmedNameMatch: true)], sample), now: stamp)
            XCTFail("bad import committed")
        } catch {}
        XCTAssertTrue(try file.load().ledger.plans.isEmpty)
        let second = ImportSelection(plan: two, used: nil, confirmedNameMatch: true)
        let saved = try await journal.edit(.addPlans([first, second], sample), now: stamp)
        XCTAssertTrue(saved.notices.isEmpty)
        XCTAssertEqual(try file.load().ledger.accounts[one.id]?.used, 25)
        XCTAssertFalse(try XCTUnwrap(saved.state.ledger.accounts[two.id]).calibrated)
        var other = Plan()
        other.name = "Overlap"
        other.quota = 100
        other.nodeIDs = ["a"]
        for duplicate in [first, ImportSelection(plan: other, used: 0, confirmedNameMatch: true)] {
            do {
                _ = try await journal.edit(.addPlans([duplicate], sample), now: stamp)
                XCTFail("duplicate or conflicting import committed")
            } catch {}
        }
        var after = sample
        after.date.addTimeInterval(1)
        after.counters["key"]?.total += 2
        let read = try await journal.record(after, revision: saved.revision, boundary: false)
        XCTAssertEqual(read?.state.ledger.accounts[one.id]?.used, 27)
        XCTAssertEqual(try file.load().ledger.plans.count, 2)
    }
}
