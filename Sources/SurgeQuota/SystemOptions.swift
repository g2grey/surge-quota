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

    static func loginDescription(_ status: SMAppService.Status, requested: Bool) -> String {
        switch status {
        case .enabled: return requested ? "" : tr("系统仍启用了登录时启动", "Open at login is still enabled in System Settings")
        case .requiresApproval: return tr("等待系统设置中批准", "Awaiting approval in System Settings")
        case .notFound: return tr("未找到可注册的应用", "Application not found")
        case .notRegistered: return requested ? tr("尚未注册登录项", "Login item not registered") : ""
        @unknown default: return tr("无法确认登录项状态", "Login item status unavailable")
        }
    }

    static func notificationDescription(_ status: UNAuthorizationStatus, requested: Bool) -> String {
        switch status {
        case .authorized, .provisional: return ""
        case .denied: return tr("已被系统禁用，请在系统设置中允许通知。", "Notifications are disabled in System Settings.")
        case .notDetermined:
            return requested
                ? tr("尚未获得通知权限。请关闭再开启「允许通知」以请求权限。",
                     "Permission hasn’t been granted. Turn notifications off and back on to request it.")
                : tr("开启时将请求通知权限。", "Enabling alerts will request notification permission.")
        default: return tr("请在系统设置中检查通知权限。", "Check notification permissions in System Settings.")
        }
    }
}
