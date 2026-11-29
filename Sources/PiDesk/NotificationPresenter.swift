import AppKit
import Foundation
import UserNotifications

/// Posts "run finished" notifications and brings the app forward when one is
/// clicked. `NSUserNotification` is gone, so this uses
/// UNUserNotificationCenter and falls back to a silent no-op when the system
/// refuses to register an unsigned build.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    private var authorized = false
    private var didRequest = false

    func prepare() {
        guard !didRequest else { return }
        didRequest = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            if let error {
                NSLog("PiDesk: notification authorization failed: \(error.localizedDescription)")
            }
            self?.authorized = granted
        }
    }

    func post(title: String, body: String, activateOnClick: Bool) {
        guard authorized else {
            NSLog("PiDesk: notification skipped (not authorized): \(title) — \(body)")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                NSLog("PiDesk: could not post notification: \(error.localizedDescription)")
            }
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
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first?.makeKeyAndOrderFront(nil)
        }
        completionHandler()
    }
}
