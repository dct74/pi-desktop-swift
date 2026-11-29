import AppKit
import SwiftUI

/// In-app banner used when macOS refuses system notifications.
///
/// An ad-hoc signed build cannot post UNUserNotificationCenter alerts ("not
/// allowed for this application"), so a floating panel is the honest fallback:
/// it shows while the app is in the background, and clicking it brings Pi Desk
/// forward. Unlike `osascript`-posted banners (which some pi extensions use and
/// which macOS attributes to Script Editor), this one belongs to Pi Desk.
@MainActor
final class ToastPresenter {
    static let shared = ToastPresenter()

    private var panel: NSPanel?
    private var dismissWorkItem: DispatchWorkItem?
    private var observingActivation = false

    func show(title: String, body: String, duration: TimeInterval = 7) {
        dismiss()

        let content = ToastView(title: title, detail: body) { [weak self] in
            self?.activateApp()
            self?.dismiss()
        }
        let hosting = NSHostingView(rootView: content)

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 96),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: visible.maxX - 336, y: visible.maxY - 112))
        }
        panel.orderFrontRegardless()
        self.panel = panel
        if !observingActivation {
            observingActivation = true
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            }
        }
        NSLog("PiDesk: toast shown visible=\(panel.isVisible) frame=\(NSStringFromRect(panel.frame)) screen=\(NSScreen.main.map { NSStringFromRect($0.visibleFrame) } ?? "nil")")

        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func dismiss() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func activateApp() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first?.makeKeyAndOrderFront(nil)
    }
}

private struct ToastView: View {
    let title: String
    let detail: String
    let onClick: () -> Void

    var body: some View {
        Button(action: onClick) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .semibold))
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                }
                Text(detail.isEmpty ? "Run finished" : detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.1)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(6)
    }
}
