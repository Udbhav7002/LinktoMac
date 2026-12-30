import Foundation
import UserNotifications

/// Bridges Android notifications into native macOS Notification Center with
/// interactive Quick Reply, Dismiss, and Mute App actions.
final class NotificationCenterBridge: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationCenterBridge()

    static let categoryDefault = "ANDROID_MIRROR"
    static let categoryReply = "ANDROID_MIRROR_REPLY"
    static let actionQuickReply = "QUICK_REPLY"
    static let actionDismiss = "DISMISS"
    static let actionMuteApp = "MUTE_APP"

    private var isConfigured = false

    private var canUseUserNotifications: Bool {
        Bundle.main.bundleIdentifier != nil
    }

    private override init() {
        super.init()
    }

    @MainActor
    private func configureIfNeeded() {
        guard canUseUserNotifications, !isConfigured else { return }
        isConfigured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let dismissAction = UNNotificationAction(
            identifier: Self.actionDismiss,
            title: "Dismiss",
            options: []
        )
        let muteAction = UNNotificationAction(
            identifier: Self.actionMuteApp,
            title: "Mute App",
            options: [.destructive]
        )
        let replyAction = UNTextInputNotificationAction(
            identifier: Self.actionQuickReply,
            title: "Reply",
            options: [],
            textInputButtonTitle: "Send",
            textInputPlaceholder: "Send reply…"
        )

        let defaultCategory = UNNotificationCategory(
            identifier: Self.categoryDefault,
            actions: [dismissAction, muteAction],
            intentIdentifiers: [],
            options: []
        )
        let replyCategory = UNNotificationCategory(
            identifier: Self.categoryReply,
            actions: [replyAction, dismissAction, muteAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([defaultCategory, replyCategory])
    }

    @MainActor
    func requestAuthorization() {
        guard canUseUserNotifications else {
            print("[LinkToMac] No bundle identifier (bare binary run) — native notifications skipped")
            return
        }
        configureIfNeeded()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
            Task { @MainActor in
                self.refreshAccessStatus()
            }
        }
    }

    @MainActor
    func refreshAccessStatus() {
        guard canUseUserNotifications else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            Task { @MainActor in
                Self.applyAccessStatus(settings.authorizationStatus)
            }
        }
    }

    @MainActor
    func post(item: AndroidNotificationItem, muted: Bool, deviceName: String? = nil, sessionId: String? = nil) {
        guard canUseUserNotifications, !muted else { return }
        configureIfNeeded()
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            Task { @MainActor in
                Self.applyAccessStatus(settings.authorizationStatus)
                guard settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional else { return }

                let content = UNMutableNotificationContent()
                if let deviceName, !deviceName.isEmpty {
                    content.title = "[\(deviceName)] \(item.appName)"
                } else {
                    content.title = item.appName
                }
                content.subtitle = item.title
                content.body = item.body
                content.sound = .default
                content.threadIdentifier = item.packageName
                content.categoryIdentifier = item.canReply ? Self.categoryReply : Self.categoryDefault
                var info: [String: Any] = [
                    "notificationId": item.id,
                    "packageName": item.packageName,
                ]
                if let sessionId {
                    info["sessionId"] = sessionId
                }
                content.userInfo = info

                let request = UNNotificationRequest(
                    identifier: item.id,
                    content: content,
                    trigger: nil
                )
                UNUserNotificationCenter.current().add(request) { error in
                    if let error {
                        print("[LinkToMac] Could not post desktop notification: \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    @MainActor
    func removeDelivered(ids: [String]) {
        guard canUseUserNotifications, !ids.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    @MainActor
    private static func applyAccessStatus(_ status: UNAuthorizationStatus) {
        let conn = ConnectionManager.shared
        switch status {
        case .authorized, .provisional:
            conn.macNotificationAccess = .granted
        case .denied:
            conn.macNotificationAccess = .denied
        default:
            conn.macNotificationAccess = .unknown
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionId = response.actionIdentifier
        let userInfo = response.notification.request.content.userInfo
        let notificationId = userInfo["notificationId"] as? String
        let packageName = userInfo["packageName"] as? String
        let sessionId = (userInfo["sessionId"] as? String).flatMap(UUID.init(uuidString:))
        let replyText = (response as? UNTextInputNotificationResponse)?.userText

        Task { @MainActor in
            defer { completionHandler() }
            switch actionId {
            case Self.actionQuickReply:
                let trimmed = replyText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if let notificationId, !trimmed.isEmpty {
                    ConnectionManager.shared.sendNotificationReply(
                        notificationId: notificationId,
                        replyText: trimmed,
                        sessionId: sessionId
                    )
                }

            case Self.actionDismiss:
                if let notificationId {
                    ConnectionManager.shared.dismissNotification(notificationId: notificationId, sessionId: sessionId)
                }

            case Self.actionMuteApp:
                if let packageName, !packageName.isEmpty {
                    let conn = ConnectionManager.shared
                    conn.mutedApps.insert(packageName)
                    let ids = conn.notifications
                        .filter { $0.packageName == packageName }
                        .map(\.id)
                    conn.notifications.removeAll { $0.packageName == packageName }
                    self.removeDelivered(ids: ids)
                }

            case UNNotificationDefaultActionIdentifier:
                DashboardNavigation.shared.openMainWindow(to: .notifications)

            default:
                break
            }
        }
    }
}
