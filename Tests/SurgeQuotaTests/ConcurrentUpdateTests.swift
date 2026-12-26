import XCTest
import QuotaCore
@testable import QuotaSurge
@testable import SurgeQuota

@MainActor
final class ConcurrentUpdateTests: XCTestCase {
    func testChecksDoNotOwnOrInvalidateMeteringTransactions() async throws {
        let dir = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        let cli = dir.appendingPathComponent("fake")
        let count = dir.appendingPathComponent("total")
        try """
        #!/bin/sh
        cd "$(dirname "$0")" || exit 1
        case "$*" in
        '--raw dump traffic-stat POLICY-NAME::') printf '{"result":{"POLICY-NAME::a::IN":{"total":%s}}}' "$(cat total)" ;;
        'dump traffic-stat POLICY-NAME::') echo 'Left [POLICY-NAME::a::IN]:' ;;
        '--raw dump policy-group-sub-policies') echo '{"map":{"Coast":[{"name":"Left","isGroup":false,"lineHash":"alpha"}]}}' ;;
        *) exit 1 ;;
        esac
        """.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        @MainActor final class Gate {
            var released = false
            var fetching = false
        }
        let gate = Gate()
        let updates = UpdateChecker(directory: dir, currentVersion: "1.2.0", fetch: {
            gate.fetching = true
            while !gate.released && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(3)) }
            return .release(UpdateVersion("1.3.0")!)
        })
        let owner = Controller(client: SurgeClient(executable: cli))
        try await owner.attach(file: file, directory: dir, updates: updates)
        defer { gate.released = true; owner.stopServices() }
        let model = owner.preferences
        var plan = Plan()
        plan.name = "Bay"
        plan.groupIDs = [opaqueID("Coast")]
        plan.quota = 4096
        func counter(_ bytes: Int) throws {
            try String(bytes).write(to: count, atomically: true, encoding: .utf8)
        }
        func until(_ ready: () -> Bool) async throws {
            let timeout = ContinuousClock.now + .seconds(5)
            while !ready() && ContinuousClock.now < timeout { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertTrue(ready())
        }
        try await model.bridge.onUpdateToggle(true)
        try await until { gate.fetching }
        try counter(1000)
        try await model.onSave(plan, 100, nil, false)
        await owner.changeStyle(.stacked)
        try await model.bridge.onPin(plan.id, false)
        let stamp = EditStamp(plan: plan, version: try XCTUnwrap(model.editVersions[plan.id]), now: Date())
        try counter(1017)
        owner.refresh()
        XCTAssertTrue(owner.refreshing)
        gate.released = true
        try await until { !owner.refreshing && !updates.checking }
        XCTAssertEqual(model.usage[plan.id], 117)
        XCTAssertEqual(updates.available, "1.3.0")
        XCTAssertEqual(model.options.style, .stacked)
        XCTAssertTrue(model.options.checkUpdates)
        XCTAssertFalse(try file.load().ledger.plans[0].pinned)
        let current = try XCTUnwrap(model.plans.first)
        model.bridge.onCheck()
        try await model.onSave(current, 133, stamp, false)
        try await until { !updates.checking }
        XCTAssertEqual(try file.load().ledger.accounts[plan.id]?.used, 133)
        try counter(1020)
        owner.refresh()
        try await until { !owner.refreshing }
        XCTAssertEqual(model.usage[plan.id], 136)
        XCTAssertNil(owner.problem)
    }
}
