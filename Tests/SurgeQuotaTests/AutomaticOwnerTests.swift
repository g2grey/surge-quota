import Foundation
import SwiftUI
import XCTest
import QuotaCore
@testable import QuotaPreferences
@testable import QuotaSurge
@testable import SurgeQuota

private enum Scenario {
    case increase, review, cancel, failure, mismatch, doubleSubmit, zero, decrease
    case gap, concurrent, stop, direction, ignore, stopCLI, resourceRecovery, revokePreview, flushFailure
}

private actor FakeProvider {
    var blocked = true
    func release() { blocked = false }
    var calls = 0
    func read(_ url: URL, scenario: Scenario) async throws -> SubscriptionResponse {
        calls += 1
        if [.cancel, .concurrent, .stop].contains(scenario) {
            while blocked { try await Task.sleep(for: .milliseconds(5)) }
        }
        if scenario == .failure { throw URLError(.timedOut) }
        let used: Int64 = switch scenario {
        case .review, .doubleSubmit: 5_000_000_001
        case .ignore: calls == 1 ? 5_000_000_001 : 10_000_000
        case .zero: 0
        default: 2_000_000_000
        }
        let total = scenario == .mismatch ? 501_000_000_000 : 500_000_000_000
        return SubscriptionResponse(body: Data("Node = ss, edge.invalid, 123".utf8),
                                    userInfo: "total=\(total);upload=\(used);download=0", title: nil)
    }
}

@MainActor final class AutomaticOwnerTests: XCTestCase {
    func testManualPreviewSurvivesRevocationAndCannotRestoreConsent() async throws { try await exercise(.revokePreview) }
    func testCancelledQuitAfterFlushFailureKeepsPauseAndRestartsSampling() async throws { try await exercise(.flushFailure) }
    func testOnlyANewVerifiedUpdateMakesOneRequest() async throws { try await exercise(.increase) }
    func testLargeReadingIsTransientAndManuallyConfirmable() async throws { try await exercise(.review) }
    func testDisableDuringRequestRejectsLateReading() async throws { try await exercise(.cancel) }
    func testFailedRequestConsumesTheEvent() async throws { try await exercise(.failure) }
    func testAllowanceMismatchDoesNotAdjust() async throws { try await exercise(.mismatch) }

    func testReentrantApplyAndDismissLeaveExactlyOneCommit() async throws { try await exercise(.doubleSubmit) }
    func testZeroNeedsExplicitConfirmation() async throws { try await exercise(.zero) }
    func testNegativeDifferenceWaitsForConfirmation() async throws { try await exercise(.decrease) }
    func testCounterDiscontinuityIsNotAChangedSubscription() async throws { try await exercise(.gap) }
    func testFrequentSamplingDuringProviderRead() async throws { try await exercise(.concurrent) }
    func testZeroDirectionAtResponseBecomesPositiveBeforeCommit() async throws { try await exercise(.direction) }
    func testCancelThenDrainBeforeShutdown() async throws { try await exercise(.stop) }

    func testIgnoredDifferenceClearsPriorCandidate() async throws { try await exercise(.ignore) }
    func testShutdownReapsAutomaticCLI() async throws { try await exercise(.stopCLI) }
    func testResourceFormatAndMissingTimeRecoverWithoutFetching() async throws { try await exercise(.resourceRecovery) }

    private func exercise(_ scenario: Scenario) async throws {
        let dir = URL(fileURLWithPath: "/tmp").appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try StateFile(directory: dir)
        let cli = dir.appendingPathComponent("fake")
        let now = Date()
        let start = now.addingTimeInterval(-87_000)
        var plan = Plan()
        plan.name = "Synthetic"
        plan.quota = 500_000_000_000
        plan.groupIDs = [opaqueID("Group")]
        plan.fixedReset = FixedReset(days: 30, year: 2020, month: 1, day: 1)
        if now.timeIntervalSince(Cycle(plan: plan, at: now).start) < 94_000 || Cycle(plan: plan, at: now).end.timeIntervalSince(now) < 600 { plan.fixedReset?.day = 10 }
        var state = AppState()
        let starting: Int64 = [.zero, .decrease].contains(scenario) ? 3_000_000_000 : 0
        try state.ledger.save(plan, used: starting, sample: Sample(date: start, nodes: [], counters: [:]), now: start)
        try file.save(state)
        try """
        #!/bin/sh
        cd "$(dirname "$0")" || exit 1
        case "$*" in
        '--raw dump traffic-stat POLICY-NAME::') if [ -f direction ]; then
            echo x >> direction
            case "$(wc -l < direction | tr -d ' ')" in
            3) echo 0 > total ;;
            4) echo 73 > total ;;
            esac
          fi
          if [ -f total ]; then
            printf '{"result":{"POLICY-NAME::a::IN":{"total":%s}}}' "$(cat total)"
            if [ -f reset ]; then
              if [ "$(wc -l < reset)" -ge 3 ]; then echo 0 > total; fi
              echo x >> reset
            fi
          else echo '{"result":{}}'; fi ;;
        'dump traffic-stat POLICY-NAME::') echo 'Node [POLICY-NAME::a::IN]:' ;;
        '--raw dump policy-group-sub-policies') echo '{"map":{"Group":[{"name":"Node","isGroup":false,"lineHash":"a"}]}}' ;;
        'profile section get Proxy Group')
          if [ -f block ]; then
            echo x > anchored
            while [ -f block ]; do sleep 0.01; done
          fi
          echo x >> scans; cat profile ;;
        '--raw external-resource list')
          if [ -f stop ]; then
            echo $$ > pid.pending && mv pid.pending pid
            exec sleep 15
          fi
          echo x >> checks; cat resources ;;
        *) exit 1 ;;
        esac
        """.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        func write(_ name: String, _ text: String) throws {
            try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let link = "https://example.invalid/a?token=synthetic"
        let profile = "Group = select, policy-path=" + link
        try write("profile", profile)
        func event(_ seconds: Int) throws {
            try write("resources", """
            {"defines":[{"type":"policy-group","path":"\(link)","ready":true,"updating":false,"updatedAt":\(Int(now.timeIntervalSince1970) - seconds)}]}
            """)
        }
        if [.concurrent, .gap].contains(scenario) { try write("total", "0") }
        try event(86_800)
        let provider = FakeProvider()
        let controller = Controller(client: SurgeClient(executable: cli, fetch: { try await provider.read($0, scenario: scenario) }))
        try await controller.attach(file: file, directory: dir)
        defer { controller.stopServices() }
        func sample() async throws {
            controller.refresh()
            while controller.refreshing { try await Task.sleep(for: .milliseconds(10)) }
            await controller.automatic.wait()
        }
        try await sample()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("checks").path))
        let stamp = EditStamp(plan: plan, version: 0, now: now)
        do { _ = try await controller.preferences.onProviderHost(plan.id, stamp) }
        catch { XCTFail("Source verification failed: \(error)"); return }
        let malformed = #"{"unexpected":"private-data"}"#
        let missing = """
        {"defines":[{"type":"policy-group","path":"\(link)","ready":true,"updating":false}]}
        """
        var diagnostics = [String]()
        if scenario == .resourceRecovery {
            for response in [malformed, missing] {
                try write("resources", response)
                do {
                    try await controller.preferences.bridge.onAutomatic(plan.id, stamp, true)
                    XCTFail("Invalid baseline must not enable checks")
                } catch let error as UserError {
                    XCTAssertFalse(error.localizedDescription.contains("private-data"))
                    diagnostics.append(error.localizedDescription)
                }
                XCTAssertNil(try file.load().ledger.accounts[plan.id]?.grant)
            }
            XCTAssertEqual(diagnostics, [AutomaticCoordinator.incompatibleResources, AutomaticCoordinator.noTime])
            guard diagnostics.count == 2 else { return }
            try event(86_800)
        }
        do { try await controller.preferences.bridge.onAutomatic(plan.id, stamp, true) }
        catch { XCTFail("Enable failed: \(error)"); return }
        controller.preferences.onProviderClear()
        let scans = dir.appendingPathComponent("scans")
        let before = try Data(contentsOf: scans)
        try await sample()
        XCTAssertEqual(try Data(contentsOf: scans), before)
        let count = await provider.calls
        XCTAssertEqual(count, 0)
        if scenario == .revokePreview {
            let model = controller.preferences
            XCTAssertTrue(controller.canAutomate)
            let editor = try XCTUnwrap(model.openEditor())
            XCTAssertFalse(controller.canAutomate)
            let manual = ProviderSession()
            editor.cancelProvider = { manual.cancel(model) }
            manual.resolve(model, id: plan.id, stamp: stamp)
            await manual.task?.value
            manual.read(model, id: plan.id)
            await manual.task?.value
            let preview = try XCTUnwrap(manual.preview)
            XCTAssertTrue(model.bridge.preview)
            try await model.bridge.onAutomatic(plan.id, stamp, false)
            XCTAssertTrue(model.bridge.preview)
            XCTAssertEqual(manual.preview?.used, preview.used)
            XCTAssertNil(try file.load().ledger.accounts[plan.id]?.grant)
            XCTAssertEqual(try file.load().ledger.accounts[plan.id]?.used, 0)
            manual.apply(model, id: plan.id) { model.closeEditor(editor) }
            await manual.task?.value
            XCTAssertFalse(model.isEditing)
            XCTAssertFalse(model.bridge.preview)
            XCTAssertEqual(try file.load().ledger.accounts[plan.id]?.used, preview.used)
            XCTAssertNil(try file.load().ledger.accounts[plan.id]?.grant)
            let reads = await provider.calls
            XCTAssertEqual(reads, 1)
            return
        }
        if scenario == .flushFailure {
            let ledger = dir.appendingPathComponent("state.json")
            let backup = dir.appendingPathComponent("saved")
            let fm = FileManager.default
            try fm.moveItem(at: ledger, to: backup)
            try fm.createDirectory(at: ledger, withIntermediateDirectories: false)
            do {
                try await controller.preferences.bridge.onAutomatic(plan.id, stamp, false)
                XCTFail("Expected revoke write failure")
            } catch { XCTAssertTrue(controller.preferences.bridge.paused.contains(plan.id)) }
            controller.stopServices()
            do {
                try await controller.finishServices()
                XCTFail("Expected final flush to fail")
            } catch is StorageError {}
            try fm.removeItem(at: ledger)
            try fm.moveItem(at: backup, to: ledger)
            let previous = try XCTUnwrap(controller.lastSuccess)
            controller.resumeAfterCancelledQuit()
            while controller.refreshing { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertGreaterThan(try XCTUnwrap(controller.lastSuccess), previous)
            XCTAssertFalse(controller.access.closing)
            XCTAssertTrue(controller.preferences.bridge.paused.contains(plan.id))
            XCTAssertEqual(controller.access.quit, .confirm)
            let reads = await provider.calls
            XCTAssertEqual(reads, 0)
            return
        }
        if scenario == .resourceRecovery {
            for (index, response) in [malformed, missing].enumerated() {
                try write("resources", response)
                controller.automatic.pollIfDue(at: .now + .seconds(70 * (index + 1)))
                await controller.automatic.wait()
                XCTAssertEqual(controller.preferences.bridge.autoMessage[plan.id], diagnostics[index])
                XCTAssertNil(controller.problem)
            }
            try event(86_800)
            controller.automatic.pollIfDue(at: .now + .seconds(210))
            await controller.automatic.wait()
            XCTAssertNil(controller.preferences.bridge.autoMessage[plan.id])
            XCTAssertNotNil(try file.load().ledger.accounts[plan.id]?.grant)
            let calls = await provider.calls
            XCTAssertEqual(calls, 0)
            return
        }
        try event(86_600)
        if scenario == .stopCLI {
            try write("stop", "")
            controller.automatic.pollIfDue(at: .now + .seconds(70))
            let pidFile = dir.appendingPathComponent("pid")
            for _ in 0..<500 where !FileManager.default.fileExists(atPath: pidFile.path) {
                try await Task.sleep(for: .milliseconds(10))
            }
            let pid = try XCTUnwrap(Int32(try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
            controller.stopServices()
            try await controller.finishServices()
            XCTAssertEqual(kill(pid, 0), -1)
            XCTAssertEqual(errno, ESRCH)
            return
        }
        if scenario == .increase {
            try write("profile", profile + "2")
            controller.automatic.pollIfDue(at: .now + .seconds(70))
            await controller.automatic.wait()
            let changed = await provider.calls
            XCTAssertEqual(changed, 0)
            XCTAssertEqual(controller.preferences.bridge.autoMessage[plan.id], AutomaticCoordinator.changed)
            try write("profile", profile)
            controller.beginQuick(plan)
            controller.automatic.pollIfDue(at: .now + .seconds(140))
            await controller.automatic.wait()
            let busy = await provider.calls
            XCTAssertEqual(busy, 0)
            controller.preferences.closeQuick()
            controller.automatic.suspend()
            controller.automatic.pollIfDue(at: .now + .seconds(210))
            await controller.automatic.wait()
            let sleeping = await provider.calls
            XCTAssertEqual(sleeping, 0)
        }
        if scenario == .gap {
            try write("total", "100")
            try write("reset", "x\n")
        }
        if scenario == .direction { try write("direction", "") }
        if scenario == .increase { controller.automatic.didSample() }
        else { controller.automatic.pollIfDue(at: .now + .seconds(70)) }
        if [.cancel, .concurrent, .stop].contains(scenario) {
            for _ in 0..<1000 {
                if await provider.calls > 0 { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let started = await provider.calls
            XCTAssertEqual(started, 1)
            if scenario == .stop {
                controller.stopServices()
                await controller.automatic.wait()
                XCTAssertEqual(try file.load().ledger.accounts[plan.id]?.used, 0)
                return
            }
            if scenario == .concurrent {
                // Hold the anchor's final local mapping lookup open after its counters
                // have been read, and let regular samples run on both sides of it.
                for i in 1...12 {
                    if i == 5 {
                        try write("block", "")
                        await provider.release()
                        let marker = dir.appendingPathComponent("anchored")
                        for _ in 0..<500 where !FileManager.default.fileExists(atPath: marker.path) {
                            try await Task.sleep(for: .milliseconds(10))
                        }
                        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
                    }
                    try write("total", String(i * 100))
                    controller.refresh()
                    while controller.refreshing { try await Task.sleep(for: .milliseconds(5)) }
                    XCTAssertEqual(controller.state.ledger.accounts[plan.id]?.used, Int64(i * 100))
                }
                try FileManager.default.removeItem(at: dir.appendingPathComponent("block"))
                await controller.automatic.wait()
                XCTAssertEqual(try file.load().ledger.accounts[plan.id]?.used, 2_000_000_800)
                try write("total", "1277")
                try await sample()
                XCTAssertEqual(controller.state.ledger.accounts[plan.id]?.used, 2_000_000_877)
                return
            }
            try await controller.preferences.bridge.onAutomatic(plan.id, stamp, false)
            await provider.release()
            await controller.automatic.wait()
            XCTAssertEqual(try file.load().ledger.accounts[plan.id]?.used, 0)
            XCTAssertNil(controller.automatic.reviews[plan.id])
            return
        }
        await controller.automatic.wait()
        controller.automatic.pollIfDue(at: .now + .seconds(280))
        await controller.automatic.wait()
        let done = await provider.calls
        XCTAssertEqual(done, 1)
        let result = try XCTUnwrap(try file.load().ledger.accounts[plan.id])
        for name in ["state.json", "auto-calibration.json"] {
            let stored = try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
            for word in ["token=synthetic", "example.invalid", "edge.invalid", "policy-path"] {
                XCTAssertFalse(stored.contains(word))
            }
        }
        if scenario == .ignore {
            let prior = try XCTUnwrap(controller.automatic.reviews[plan.id])
            // Age the synthetic last request without changing the event or the live ledger.
            let side = dir.appendingPathComponent("auto-calibration.json")
            var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: side)) as? [String: Any])
            json["attempts"] = [prior.grant.resource: now.addingTimeInterval(-86_550).timeIntervalSinceReferenceDate]
            try JSONSerialization.data(withJSONObject: json).write(to: side)
            try event(50)
            controller.automatic.pollIfDue(at: .now + .seconds(350))
            await controller.automatic.wait()
            let calls = await provider.calls
            XCTAssertEqual(calls, 2)
            XCTAssertNil(controller.automatic.reviews[plan.id])
            let updated = try XCTUnwrap(try file.load().ledger.accounts[plan.id])
            XCTAssertEqual(updated.used, 0)
            XCTAssertNil(updated.adjustment)
            XCTAssertNotEqual(updated.checkedAt, prior.checked)
            return
        }
        if scenario == .direction {
            XCTAssertEqual(result.used, 2_000_000_073)
            XCTAssertEqual(result.adjustment, 2_000_000_000)
            try write("total", "92")
            try await sample()
            XCTAssertEqual(controller.state.ledger.accounts[plan.id]?.used, 2_000_000_092)
            return
        }
        if scenario == .gap {
            XCTAssertNil(result.adjustment)
            let message = try XCTUnwrap(controller.preferences.bridge.autoMessage[plan.id])
            XCTAssertNotEqual(message, AutomaticCoordinator.changed)
            XCTAssertNotEqual(message, AutomaticCoordinator.noTime)
            try await controller.preferences.onSave(plan, 42, stamp, false)
            XCTAssertNil(controller.preferences.bridge.autoMessage[plan.id])
            return
        }
        if [.doubleSubmit, .decrease, .zero].contains(scenario) {
            let review = try XCTUnwrap(controller.automatic.reviews[plan.id])
            XCTAssertEqual(result.used, starting)
            XCTAssertNil(result.adjustedAt)
            XCTAssertNotNil(result.checkedAt)
            controller.preferences.bridge.busy = true
            await controller.automatic.confirm(plan.id)
            controller.preferences.bridge.busy = false
            XCTAssertTrue(controller.automatic.reviews[plan.id]?.valid(at: Date()) == true)
            let first = Task { await controller.automatic.confirm(plan.id) }
            for _ in 0..<100 where !controller.access.saving { await Task.yield() }
            if scenario == .doubleSubmit {
                XCTAssertEqual(controller.automatic.submitting, plan.id)
                await controller.automatic.confirm(plan.id)
                XCTAssertTrue(controller.automatic.reviews[plan.id]?.valid(at: Date()) == true)
                controller.automatic.dismiss(plan.id)
                XCTAssertNotNil(controller.automatic.reviews[plan.id])
            }
            await first.value
            XCTAssertNil(controller.automatic.submitting)
            XCTAssertNil(controller.automatic.reviews[plan.id])
            XCTAssertEqual(try file.load().ledger.accounts[plan.id]?.used, review.provider)
            let version = controller.preferences.editVersions[plan.id]
            await controller.automatic.confirm(plan.id)
            XCTAssertEqual(controller.preferences.editVersions[plan.id], version)
            return
        }
        if scenario == .review {
            let review = try XCTUnwrap(controller.automatic.reviews[plan.id])
            XCTAssertTrue(review.valid(at: Date()))
            let meter = Meter(plan: plan, state: controller.state, now: Date())
            for scheme in [ColorScheme.light, .dark] {
                let row = MeterRow(meter: meter, expanded: true, review: review, calibrate: {})
                    .frame(width: 370).environment(\.colorScheme, scheme)
                let size = try XCTUnwrap(ImageRenderer(content: row).nsImage).size
                XCTAssertEqual(size.width, 370)
                XCTAssertGreaterThan(size.height, 155)
            }
            XCTAssertFalse(review.valid(at: review.deadline))
            XCTAssertEqual(result.used, 0)
            XCTAssertFalse(result.uncertain)
            let summary = await controller.handle(.redacted)
            XCTAssertEqual(summary.summaries?.first?.usedBytes, 0)
            await controller.automatic.confirm(plan.id)
            XCTAssertEqual(try file.load().ledger.accounts[plan.id]?.used, 5_000_000_001)
            XCTAssertNil(controller.automatic.reviews[plan.id])
            let requests = await provider.calls
            XCTAssertEqual(requests, 1)
            return
        }
        if scenario == .mismatch || scenario == .failure {
            XCTAssertEqual(result.used, 0)
            XCTAssertNil(result.adjustedAt)
            XCTAssertNil(controller.automatic.reviews[plan.id])
            XCTAssertNotNil(controller.preferences.bridge.autoMessage[plan.id])
            return
        }
        XCTAssertEqual(result.used, 2_000_000_000)
        XCTAssertEqual(result.adjustment, 2_000_000_000)
        XCTAssertNotNil(result.checkedAt)
        XCTAssertNotNil(result.adjustedAt)
        XCTAssertNotEqual(controller.preferences.editVersions[plan.id, default: 0], 0)
        let model = controller.preferences
        let editor = try XCTUnwrap(model.openEditor())
        let afterAdjustment = model.stamp(plan)
        model.report(editor, dirty: true)
        var draft = plan
        draft.shortName = "Edited"
        let ledger = dir.appendingPathComponent("state.json")
        let backup = dir.appendingPathComponent("backup")
        let fm = FileManager.default
        try fm.moveItem(at: ledger, to: backup)
        try fm.createDirectory(at: ledger, withIntermediateDirectories: false)
        do {
            try await controller.preferences.bridge.onAutomatic(plan.id, stamp, false)
            XCTFail("Disable should report persistence failure")
        } catch { XCTAssertTrue(controller.preferences.bridge.paused.contains(plan.id)) }
        XCTAssertTrue(model.bridge.dirty)
        XCTAssertTrue(model.editor === editor)
        XCTAssertFalse(controller.canAutomate)
        try fm.removeItem(at: ledger)
        try fm.moveItem(at: backup, to: ledger)
        try fm.removeItem(at: cli)
        do { try await controller.preferences.bridge.onAutomatic(plan.id, stamp, false) }
        catch { XCTFail("Disable failed: \(error)"); return }
        let revoked = try file.load()
        XCTAssertNil(revoked.ledger.accounts[plan.id]?.grant)
        XCTAssertEqual(revoked.ledger.plans.first?.shortName, plan.shortName)
        XCTAssertTrue(model.bridge.dirty)
        XCTAssertFalse(model.bridge.paused.contains(plan.id))
        XCTAssertTrue(afterAdjustment.matches(plan, version: model.editVersions[plan.id, default: 0], now: Date()))
        try await model.onSave(draft, nil, afterAdjustment, false)
        model.closeEditor(editor)
        let saved = try file.load()
        XCTAssertEqual(saved.ledger.plans.first?.shortName, "Edited")
        XCTAssertNil(saved.ledger.accounts[plan.id]?.grant)
    }
}
