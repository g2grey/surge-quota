import XCTest
import ServiceManagement
import UserNotifications
import QuotaCore
@testable import SurgeQuota

@MainActor
final class IntegrationTests: XCTestCase {
    func testDeniedPermissionCannotCommitOrStartLoginItem() async throws {
        var prompts = 0
        var registrations = [Bool]()
        let system = SystemOptions(requestNotification: { prompts += 1; return false },
                                   setLogin: { registrations.append($0) })
        var desired = Options()
        XCTAssertFalse(desired.reminders.enabled)
        XCTAssertFalse(desired.login)
        desired.reminders.enabled = true
        desired.login = true
        do {
            try await system.apply(desired, from: Options()) { XCTFail("denied settings committed") }
            XCTFail("denied settings accepted")
        } catch is UserError {}
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(registrations, [])
    }

    func testExistingOptionsDoNotPromptAgainAndLoginRollsBackAfterWriteFailure() async throws {
        var registrations = [Bool]()
        let system = SystemOptions(requestNotification: { XCTFail("unexpected prompt"); return true },
                                   setLogin: { registrations.append($0) })
        var prior = Options()
        prior.reminders.enabled = true
        try await system.apply(prior, from: prior) {}
        var desired = prior
        desired.login = true
        do {
            try await system.apply(desired, from: prior) { throw StorageError.writeFailed }
            XCTFail("lost persistence failure")
        } catch StorageError.writeFailed {}
        XCTAssertEqual(registrations, [true, false])
        XCTAssertNotEqual(SystemOptions.loginDescription(.requiresApproval, requested: true),
                          SystemOptions.loginDescription(.enabled, requested: true))
        desired.reminders.enabled = false
        try await system.apply(desired, from: prior) {}
        try await system.apply(Options(), from: desired) {}
        XCTAssertEqual(registrations, [true, false, true, false])
    }

    func testSystemMessagesPreservePermissionAndLoginProblems() async {
        XCTAssertTrue(SystemOptions.loginDescription(.enabled, requested: true).isEmpty)
        XCTAssertTrue(SystemOptions.loginDescription(.notRegistered, requested: false).isEmpty)
        XCTAssertFalse(SystemOptions.loginDescription(.enabled, requested: false).isEmpty)
        XCTAssertFalse(SystemOptions.loginDescription(.notRegistered, requested: true).isEmpty)
        XCTAssertFalse(SystemOptions.loginDescription(.notFound, requested: true).isEmpty)
        for requested in [false, true] {
            XCTAssertTrue(SystemOptions.notificationDescription(.authorized, requested: requested).isEmpty)
            XCTAssertTrue(SystemOptions.notificationDescription(.provisional, requested: requested).isEmpty)
            XCTAssertFalse(SystemOptions.notificationDescription(.denied, requested: requested).isEmpty)
            let prompt = SystemOptions.notificationDescription(.notDetermined, requested: requested)
            XCTAssertFalse(prompt.isEmpty)
            XCTAssertEqual(prompt.contains(tr("关闭再开启", "off and back on")), requested)
        }
    }

    func testOnlyMissingOrConflictingPlansNeedAnAlert() async throws {
        var p = Plan()
        p.name = "Pool"
        p.prefixes = ["Sky"]
        let nodes = [Node(id: "a", name: "Sky 1"), Node(id: "b", name: "Other 2")]
        let assigned = Ownership(plans: [p], nodes: nodes)
        XCTAssertNil(Controller.mappingWarning([p], assigned, unknown: 0))
        let empty = Ownership(plans: [p], nodes: [nodes[1]])
        XCTAssertTrue(Controller.mappingWarning([p], empty, unknown: 0)?.contains(p.name) == true)
        var second = p
        second.id = UUID()
        second.name = "Other"
        let both = [p, second]
        let conflict = Ownership(plans: both, nodes: nodes)
        let message = Controller.mappingWarning(both, conflict, unknown: 0)
        XCTAssertTrue(message?.contains(p.name) == true)
        XCTAssertTrue(message?.contains(second.name) == true)
    }
}
