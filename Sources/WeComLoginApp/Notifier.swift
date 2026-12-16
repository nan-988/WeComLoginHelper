import Foundation
import UserNotifications
import WeComLoginCore

public final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    public static let shared = Notifier()

    private var isAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public func requestAuthorization() {
        guard isAppBundle else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    public func notify(title: String, body: String) {
        let safeBody = URLValidator.redactSensitive(body)
        guard isAppBundle else { return }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = safeBody
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "wecom-login-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
