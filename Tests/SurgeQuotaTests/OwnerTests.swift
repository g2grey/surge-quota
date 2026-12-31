import XCTest
import AppKit
import SwiftUI
@testable import QuotaPreferences
import QuotaCore
@testable import QuotaSurge
@testable import SurgeQuota

@MainActor
final class OwnerTests: XCTestCase {
    func testEmptyOwnerAndAgentCalibrationUseSameLiveLedger() async throws {
        let dir = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        let cli = dir.appendingPathComponent("fake")
        try """
        #!/bin/sh
        echo x >> "$0.calls"
        case "$*" in
        '--raw dump traffic-stat POLICY-NAME::') echo '{"result":{}}' ;;
        'dump traffic-stat POLICY-NAME::') echo 'No records' ;;
        'profile section get Proxy Group') cat "$0.profile" ;;
        '--raw dump policy-group-sub-policies') echo '{"map":{"Mix":[{"name":"North","isGroup":false}]}}' ;;
        *) exit 1 ;;
        esac
        """.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let controller = Controller(client: SurgeClient(executable: cli))
        try await controller.attach(file: file, directory: dir)
        defer { controller.stopServices() }
        controller.refresh()
        XCTAssertFalse(controller.refreshing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.path + ".calls"))
        let model = controller.preferences
        model.onCheckInstallation()
        let found = model.connection
        try await model.onOptions(model.options)
        XCTAssertEqual(model.connection, found)
        do { _ = try await model.onDiscover(); XCTFail("Unsupported command should fail") }
        catch {
            XCTAssertEqual(model.connection, model.diagnostic(error))
            let failure = model.connection
            try await model.onOptions(model.options)
            XCTAssertEqual(model.connection, failure)
        }
        let profile = cli.appendingPathExtension("profile")
        try "Mix = select, North".write(to: profile, atomically: true, encoding: .utf8)
        let none = try await model.onDiscover()
        XCTAssertTrue(none.isEmpty)
        let empty = model.connection
        XCTAssertNotEqual(found, empty)
        try "Mix = select, policy-path=https://example.invalid/synthetic".write(to: profile, atomically: true, encoding: .utf8)
        let rows = try await model.onDiscover()
        XCTAssertEqual(rows.count, 1)
        XCTAssertNotEqual(model.connection, empty)
        XCTAssertEqual(model.connection, tr("已连接本机 Surge", "Connected to Surge"))
        let hidden = dir.appendingPathComponent("unavailable")
        try FileManager.default.moveItem(at: cli, to: hidden)
        model.onRetry()
        while controller.refreshing { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(controller.problem)
        try FileManager.default.moveItem(at: hidden, to: cli)
        model.onRetry()
        while controller.refreshing { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(controller.problem)
        XCTAssertEqual(model.nodes.first?.name, "North")
        XCTAssertEqual(model.connection, tr("已读取本机节点", "Local proxies loaded"))
        var plan = Plan()
        plan.name = "Sky"
        plan.quota = 1000
        plan.groupIDs = [opaqueID("Mix")]
        try await model.onSave(plan, 10, nil, false)
        func query() async -> AgentResponse { await controller.handle(.status) }
        let closed = await query()
        XCTAssertNil(closed.plans?.first?.token)
        var options = model.options
        options.cliWrite = true
        try await model.onOptions(options)
        let live = await query()
        let token = try XCTUnwrap(live.plans?.first?.token)
        let summary = await Task.detached {
            AgentCLI.run(["status", "--redacted", "--json"], directory: dir)
        }.value
        XCTAssertTrue(summary.ok)
        XCTAssertNil(summary.plans)
        XCTAssertEqual(summary.source, "live")
        XCTAssertEqual(summary.summaries?.first?.usedBytes, 10)
        let text = String(decoding: try summary.json(), as: UTF8.self)
        for hidden in [token, plan.name, plan.id.uuidString, "token", "sampledAt", "resetAt"] {
            XCTAssertFalse(text.contains(hidden))
        }
        let request = AgentRequest.calibrate(.init(id: plan.id, token: token, bytes: 125, remaining: true, confirmZero: false))
        let version = model.editVersions[plan.id]
        try await model.bridge.onPin(plan.id, false)
        try await model.onOrder([plan.id])
        XCTAssertEqual(model.editVersions[plan.id], version)
        XCTAssertFalse(try file.load().ledger.plans[0].pinned)
        XCTAssertEqual(model.usage[plan.id], 10)
        model.beginQuick(plan)
        let busy = await controller.handle(request)
        XCTAssertEqual(busy.error, .busy)
        model.closeQuick()
        let done = await controller.handle(request)
        XCTAssertTrue(done.ok)
        XCTAssertNil(model.bridge.feedback)
        XCTAssertNil(controller.panelFeedback)
        XCTAssertNotNil(model.bridge.calibratedAt[plan.id])
        XCTAssertFalse(try file.load().ledger.plans[0].pinned)
        XCTAssertEqual(try file.load().ledger.accounts[plan.id]?.used, 875)
        let replay = await controller.handle(request)
        XCTAssertEqual(replay.error, .stale)
        let fresh = await query()
        let pending = AgentRequest.calibrate(.init(id: plan.id, token: try XCTUnwrap(fresh.plans?.first?.token),
                                                   bytes: 100, remaining: false, confirmZero: false))
        try await model.onOptions(Options())
        let forbidden = await controller.handle(pending)
        XCTAssertEqual(forbidden.error, .writeDisabled)
        try await model.onOptions(options)
        let revoked = await controller.handle(pending)
        XCTAssertEqual(revoked.error, .stale)
        try await model.onRemove(plan.id)
        controller.refresh()
        XCTAssertFalse(controller.refreshing)
        XCTAssertNil(controller.lastSuccess)
        XCTAssertTrue(controller.state.ledger.plans.isEmpty)
    }

    func testOnlyTimelyEditsMayServeAsBoundarySamples() {
        let edge = Date(timeIntervalSince1970: 1_705_320_000)
        func eligible(_ offset: Double, _ sample: Double) -> Bool {
            let schedule = ResetSchedule(edges: [edge])
            return schedule.boundary(started: edge.addingTimeInterval(offset), sampled: edge.addingTimeInterval(sample)) == edge
        }
        XCTAssertTrue(eligible(-2, 1))
        XCTAssertTrue(eligible(1, 5))
        XCTAssertFalse(eligible(-1, -0.1))
        XCTAssertFalse(eligible(8, 9))
        XCTAssertFalse(eligible(-2, 9))
    }
}

extension OwnerTests {
    func testProviderReviewRejectsReboundThenAppliesFreshUsageAndOnlyNewTraffic() async throws {
        let dir = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        let cli = dir.appendingPathComponent("fake")
        let count = dir.appendingPathComponent("total")
        try """
        #!/bin/sh
        cd "$(dirname "$0")" || exit 1
        case "$*" in
        'profile section get Proxy Group') echo 'Coast = select, policy-path=https://test.invalid/ephemeral' ;;
        '--raw dump traffic-stat POLICY-NAME::') printf '{"result":{"POLICY-NAME::a::IN":{"total":%s}}}' "$(cat total)" ;;
        'dump traffic-stat POLICY-NAME::') echo 'Left [POLICY-NAME::a::IN]:' ;;
        '--raw dump policy-group-sub-policies') echo '{"map":{"Coast":[{"name":"Left","isGroup":false,"lineHash":"alpha"}]}}' ;;
        *) exit 1 ;;
        esac
        """.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let client = SurgeClient(executable: cli) { _ in
            SubscriptionResponse(body: Data("Left = https, test.invalid, 443".utf8),
                                 userInfo: "total=1000;upload=250;download=150", title: nil)
        }
        let controller = Controller(client: client)
        try await controller.attach(file: file, directory: dir)
        defer { controller.stopServices() }
        let model = controller.preferences
        var p = Plan()
        p.name = "Sky"
        p.quota = 1000
        p.groupIDs = [opaqueID("Coast")]
        func counter(_ value: Int) throws {
            try String(value).write(to: count, atomically: true, encoding: .utf8)
        }
        func review() async throws {
            let stamp = EditStamp(plan: p, version: model.editVersions[p.id, default: 0], now: Date())
            let host = try await model.onProviderHost(p.id, stamp)
            XCTAssertEqual(host, "test.invalid")
            _ = try await model.onProviderRead(p.id)
        }
        try counter(1050)
        try await model.onSave(p, 100, nil, false)
        try await review()
        try counter(10)
        controller.refresh()
        while controller.refreshing { try await Task.sleep(for: .milliseconds(10)) }
        try counter(1120)
        do {
            try await model.onProviderApply(p.id)
            XCTFail("intermediate rollback was ignored")
        } catch is UserError {}
        XCTAssertEqual(model.usage[p.id], 100)
        try await review()
        try counter(1170)
        try await model.onProviderApply(p.id)
        XCTAssertEqual(model.usage[p.id], 450)
        let data = try file.load()
        XCTAssertEqual(data.ledger.accounts[p.id]?.used, 450)
        XCTAssertEqual(data.ledger.accounts[p.id]?.uncertain, false)
        // A newer sample can cross the proposed limit after the editor opens.
        let stamp = model.stamp(p)
        var reduced = p
        reduced.quota = 460
        try counter(1200)
        do {
            try await model.onSave(reduced, 400, stamp, false)
            XCTFail("Expected an unconfirmed reduction to fail")
        } catch let conflict as AllowanceConflict {
            XCTAssertEqual(conflict.used, 480)
        }
        XCTAssertEqual(try file.load().ledger.plans.first?.quota, 1000)
        try await model.onSave(reduced, 400, stamp, true)
        let adjusted = try file.load()
        XCTAssertEqual(adjusted.ledger.accounts[p.id]?.used, 400)
        XCTAssertEqual(adjusted.ledger.plans.first?.quota, 460)
        let json = try String(contentsOf: dir.appendingPathComponent("state.json"), encoding: .utf8)
        for value in ["ephemeral", "test.invalid", "Left", "alpha", "Coast"] { XCTAssertFalse(json.contains(value)) }
    }
}

extension OwnerTests {
    func testBackoffAndLateEditCannotBuryAnotherPlansReset() throws {
        let start = Date(timeIntervalSince1970: 1_705_320_000)
        var a = Plan()
        a.name = "East"
        a.quota = 1000
        a.timeZone = "UTC"
        var b = a
        b.name = "West"
        b.id = UUID()
        b.minute = 1
        var c = a
        c.id = UUID()
        c.name = "Central"
        c.day = 7
        var ledger = Ledger()
        let initial = Sample(date: start, nodes: [], counters: [:])
        for plan in [a, b, c] { try ledger.save(plan, used: 100, sample: initial, now: start) }
        let schedule = ResetSchedule(edges: Set(ledger.accounts.values.map(\.cycle.end)))
        let edge = Cycle(plan: b, at: start).end
        XCTAssertEqual(schedule.delay(at: edge.addingTimeInterval(-5), normal: 40, retrying: true), 5)
        let now = edge.addingTimeInterval(1)
        let sample = Sample(date: now, nodes: [], counters: [:])
        let boundary = schedule.boundary(started: now, sampled: now)
        XCTAssertEqual(boundary, edge)
        try ledger.save(c, used: 5, sample: sample, now: now, boundary: boundary)
        XCTAssertEqual(ledger.accounts[a.id]?.reason, .missedReset)
        XCTAssertEqual(ledger.accounts[b.id]?.calibrated, true)
        XCTAssertEqual(ledger.accounts[b.id]?.used, 0)
        XCTAssertEqual(ledger.accounts[c.id]?.used, 5)
    }

    func testWakeKeepsFutureResetsAndExcludesSleepingOnesEvenAfterAnEdit() {
        let edge = Date(timeIntervalSince1970: 1_705_320_000)
        let old = edge.addingTimeInterval(-60)
        var schedule = ResetSchedule(edges: [edge, old])
        let wake = old.addingTimeInterval(1)
        schedule.woke(at: wake)
        schedule.update(edges: [old, edge])
        XCTAssertNil(schedule.boundary(started: wake, sampled: wake))
        XCTAssertEqual(schedule.delay(at: wake, normal: 60, retrying: true), 59)
        XCTAssertEqual(schedule.boundary(started: edge.addingTimeInterval(-1),
                                         sampled: edge.addingTimeInterval(0.5)), edge)
    }

    func testDeferredBoundaryRequiresActualOverlapAndFreshFollowUp() {
        let edge = Date(timeIntervalSince1970: 1_705_320_000)
        let start = edge.addingTimeInterval(-1)
        let finish = edge.addingTimeInterval(4)
        var schedule = ResetSchedule(edges: [edge])
        XCTAssertNil(schedule.boundary(started: start, sampled: start))
        schedule.finished(sampled: start, at: finish)
        XCTAssertLessThan(schedule.delay(at: finish, normal: 60, retrying: false), 0.1)
        XCTAssertEqual(schedule.boundary(started: finish, sampled: finish.addingTimeInterval(1)), edge)
        XCTAssertNil(schedule.boundary(started: finish, sampled: edge.addingTimeInterval(30)))
        schedule.failed()
        XCTAssertNil(schedule.boundary(started: finish, sampled: finish))
        schedule.finished(sampled: start, at: finish)
        schedule.woke(at: finish)
        XCTAssertNil(schedule.boundary(started: finish, sampled: finish))
    }
}

extension OwnerTests {
    func testReopeningHiddenSettingsPreservesTheNewEditorLock() async throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        let controller = Controller(client: SurgeClient(executable: dir.appendingPathComponent("absent")))
        try await controller.attach(file: file, directory: dir)
        defer { controller.stopServices() }
        let model = controller.preferences
        var p = Plan()
        p.name = "Sky"
        p.quota = 100
        try await model.onSave(p, nil, nil, false)
        var options = Options()
        options.cliWrite = true
        try await model.onOptions(options)
        let live = await controller.handle(.status)
        let token = try XCTUnwrap(live.plans?.first?.token)
        let request = AgentRequest.calibrate(.init(id: p.id, token: token, bytes: 42, remaining: false, confirmZero: false))

        let window = controller.prepareSettingsWindow(.provider(p.id))
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        var old = window.contentViewController
        XCTAssertNotNil(old)
        window.orderFront(nil)
        XCTAssertTrue(model.isEditing)
        window.close()
        XCTAssertNil(window.contentViewController)
        XCTAssertFalse(model.isEditing)

        XCTAssertTrue(controller.prepareSettingsWindow(.provider(p.id)) === window)
        XCTAssertFalse(window.contentViewController === old)
        // Ordering the transparent window in again starts a new AppKit close cycle.
        window.orderFront(nil)
        old = nil
        let deadline = ContinuousClock.now + .seconds(2)
        while model.cancelProvider == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(window.alphaValue, 0)
        XCTAssertTrue(model.isEditing)
        XCTAssertNotNil(model.cancelProvider)
        let active = try XCTUnwrap(model.editor)
        let content = window.contentViewController
        XCTAssertTrue(controller.prepareSettingsWindow(.more(UUID())) === window)
        XCTAssertTrue(active === model.editor)
        XCTAssertTrue(content === window.contentViewController)
        XCTAssertNotNil(model.bridge.hint)
        model.beginQuick(p)
        XCTAssertNil(model.quick)
        let busy = await controller.handle(request)
        XCTAssertEqual(busy.error, .busy)
        window.close()
        XCTAssertNil(window.contentViewController)
        XCTAssertFalse(model.isEditing)
    }
}
