import AppKit
import Foundation
import UserNotifications

/// Posts "run finished" notifications and brings the app forward when one is
/// clicked.
///
/// Lessons from testing: `osascript`-posted notifications (some pi extensions
/// shell out to `display notification`) belong to Script Editor, so clicking one
/// opens the wrong app. Pi Desk only ever posts through UNUserNotificationCenter,
/// and logs the authorization state so a "why no banner" question is answerable.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    private var authorization: UNAuthorizationStatus = .notDetermined
    private var didRequest = false

    /// A bare executable (`.build/debug/PiDesk`, how the self test drives the UI)
    /// has no bundle, and `UNUserNotificationCenter.current` traps in that case.
    private var hasBundle: Bool { Bundle.main.bundleIdentifier != nil }

    func prepare() {
        guard !didRequest else { return }
        didRequest = true
        guard hasBundle else {
            authorization = .denied
            NSLog("PiDesk: running unbundled — system notifications disabled")
            return
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.getNotificationSettings { [weak self] settings in
            self?.authorization = settings.authorizationStatus
            NSLog("PiDesk: notification status=\(settings.authorizationStatus.rawValue)")
        }
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            if let error {
                NSLog("PiDesk: notification authorization failed: \(error.localizedDescription)")
            }
            self?.authorization = granted ? .authorized : .denied
            NSLog("PiDesk: notification authorization granted=\(granted)")

            if ProcessInfo.processInfo.environment["PIDESK_TEST_NOTIFY"] == "1" {
                self?.post(title: "Pi Desk test", body: "Click me — this banner belongs to Pi Desk.", activateOnClick: true)
            }
        }
    }

    var statusDescription: String {
        guard hasBundle else { return "unavailable (unbundled build)" }
        switch authorization {
        case .authorized, .provisional: return "authorized"
        case .denied: return "denied"
        case .notDetermined: return "not determined"
        @unknown default: return "unknown"
        }
    }

    func post(title: String, body: String, activateOnClick: Bool) {
        guard hasBundle, authorization == .authorized || authorization == .provisional else {
            NSLog("PiDesk: notification skipped (status=\(statusDescription)): \(title) — \(body)")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["pidesk": true]
        let request = UNNotificationRequest(identifier: "pidesk-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                NSLog("PiDesk: could not post notification: \(error.localizedDescription)")
            } else {
                NSLog("PiDesk: posted notification: \(title)")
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
        NSLog("PiDesk: notification clicked")
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first?.makeKeyAndOrderFront(nil)
        }
        completionHandler()
    }
}
