import AppKit
import MenuBarCore
import UserNotifications

final class MRNotifier: NSObject, UNUserNotificationCenterDelegate {
    private static let urlKey = "url"

    private let center: UNUserNotificationCenter

    /// Nil under `swift run`: `UNUserNotificationCenter.current()` traps without an app bundle.
    init?(bundle: Bundle = .main) {
        guard bundle.bundleIdentifier != nil else { return nil }

        center = UNUserNotificationCenter.current()
        super.init()
        center.delegate = self
    }

    func requestAuthorization() {
        center.requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error { NSLog("%@", "MRNotifier: authorization failed: \(error.localizedDescription)") }
        }
    }

    func deliver(_ events: [MRNotificationEvent]) {
        for event in events {
            let content = MRNotificationContent(event)
            let notification = UNMutableNotificationContent()
            notification.title = content.title
            notification.body = content.body
            notification.sound = .default
            notification.userInfo = [Self.urlKey: content.url.absoluteString]
            let request = UNNotificationRequest(identifier: content.identifier, content: notification, trigger: nil)
            center.add(request) { error in
                if let error { NSLog("%@", "MRNotifier: \(content.identifier) not delivered: \(error.localizedDescription)") }
            }
        }
    }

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
        let link = response.notification.request.content.userInfo[Self.urlKey] as? String

        if let url = link.flatMap(URL.init(string:)) { NSWorkspace.shared.open(url) }

        completionHandler()
    }
}
