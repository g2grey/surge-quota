import QuotaCore
import ServiceManagement
import UserNotifications

@MainActor
struct SystemOptions {
    var requestNotification: () async throws -> Bool
    var setLogin: (Bool) async throws -> Void

    static let shared = SystemOptions(requestNotification: {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }, setLogin: { enabled in
        if enabled { try SMAppService.mainApp.register() }
        else { try await SMAppService.mainApp.unregister() }
    })

    func apply(_ desired: Options, from previous: Options, commit: () async throws -> Void) async throws {
        if desired.reminders.enabled && !previous.reminders.enabled {
            guard try await requestNotification() else {
                throw UserError(tr("请在系统设置中允许通知", "Allow notifications in System Settings"))
            }
        }
        let changed = desired.login != previous.login
        if changed { try await setLogin(desired.login) }
        do {
            try await commit()
        } catch {
            if changed { try? await setLogin(previous.login) }
            throw error
        }
    }

    static func loginDescription(_ status: SMAppService.Status) -> String {
        switch status {
        case .enabled: return tr("已启用", "Enabled")
        case .requiresApproval: return tr("等待系统设置中批准", "Awaiting approval in System Settings")
        case .notFound: return tr("未找到可注册的应用", "Application not found")
        default: return tr("未注册", "Not registered")
        }
    }
}
