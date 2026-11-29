import AppKit
import SwiftUI

@MainActor
enum PiDeskMain {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)

        let store = AppStore()
        let content = ContentView(store: store)
            .frame(minWidth: 860, minHeight: 560)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Pi Desk"
        window.titlebarAppearsTransparent = true
        window.center()
        // NSHostingController (not a raw NSHostingView) is what gives SwiftUI the
        // responder chain and accessibility tree it expects inside a hand-built window.
        window.contentViewController = NSHostingController(rootView: content)
        window.makeKeyAndOrderFront(nil)

        let delegate = AppDelegate(onReady: { store.bootstrap() })
        app.delegate = delegate
        app.activate(ignoringOtherApps: true)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let onReady: () -> Void

    init(onReady: @escaping () -> Void) {
        self.onReady = onReady
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { self.onReady() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
