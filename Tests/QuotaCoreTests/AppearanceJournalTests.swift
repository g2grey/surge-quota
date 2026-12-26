import Foundation
import XCTest
@testable import QuotaCore

@MainActor
final class AppearanceJournalTests: XCTestCase {
    func testClearingOverridesIsOneEditPreservingUsageAndTheme() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        let journal = try Journal(file: file)
        let now = Date(timeIntervalSince1970: 1_705_320_000)
        var plan = Plan()
        plan.name = "Pine"
        plan.quota = 100
        plan.nodeIDs = ["a"]
        plan.appearance = PlanAppearance(bar: "ABCD12")
        let sample = Sample(date: now, nodes: [Node(id: "a", name: "A")], counters: ["x": Counter(nodeID: "a", total: 200)])
        let initial = try await journal.edit(.save(plan, 36, sample), now: now)
        let edit = EditStamp(plan: plan, version: initial.editVersions[plan.id]!, now: now)
        var global = initial.state.options
        global.theme = .tide
        let changed = try await journal.edit(.options(global), now: now)
        XCTAssertEqual(changed.state.ledger.plans.first?.appearance, plan.appearance)
        let result = try await journal.edit(.clearAppearances, now: now)
        XCTAssertEqual(result.revision, changed.revision + 1)
        XCTAssertEqual(result.state.options, changed.state.options)
        XCTAssertNil(result.state.ledger.plans.first?.appearance)
        XCTAssertNil(try file.load().ledger.plans.first?.appearance)
        XCTAssertEqual(Meter(plan: result.state.ledger.plans[0], state: result.state, now: now).used, 36)
        XCTAssertFalse(edit.matches(plan, version: result.editVersions[plan.id]!, now: now))
    }
}
