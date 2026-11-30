import AppKit
import SwiftUI

@MainActor
enum PiDeskMain {
    static func run() {
        // AppKit waits 1s before showing a tooltip by default; this makes the
        // .help() tips appear almost immediately.
        UserDefaults.standard.set(150, forKey: "NSInitialToolTipDelay")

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

        // Tooltips come from NSToolbarItem rather than SwiftUI's .help(): an item
        // whose *view* also carries a tip makes AppKit show two tooltips anchored
        // differently (the tip appears low, then jumps up within a second).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { installToolbarTips(window: window) }

        // SwiftUI must not drive the window size: with a sizing option set, the
        // hosting controller resizes the window to its ideal content size on
        // every layout pass, which throws away the restored frame.
        let hosting = NSHostingController(rootView: content)
        hosting.sizingOptions = []
        window.contentViewController = hosting

        window.setFrameAutosaveName("PiDeskMainWindow")
        if !window.setFrameUsingName("PiDeskMainWindow") {
            window.setContentSize(NSSize(width: 1080, height: 720))
            window.center()
        }
        window.makeKeyAndOrderFront(nil)

        // The window-frame rewrite dropped this call once: without a main menu
        // macOS shows no menu bar at all (no Cmd-Q, no Settings, no Edit menu).
        installMainMenu(store: store)
        installQuitMonitor(onForceQuit: { store.shutdown() })
        if (NSApp.mainMenu?.items.count ?? 0) < 3 {
            NSLog("PiDesk: main menu was not installed — menu bar will be missing")
        }

        let delegate = AppDelegate(
            onReady: { store.bootstrap() },
            onShutdown: { store.shutdown() }
        )
        app.delegate = delegate
        app.activate(ignoringOtherApps: true)
        app.run()
    }
}

/// A hand-built app has no nib, so the menu bar (and its shortcuts) is created
/// here. Without it Cmd-Q / Cmd-, / Cmd-J do nothing.
@MainActor
func installMainMenu(store: AppStore) {
    let mainMenu = NSMenu()

    let appMenuItem = NSMenuItem()
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "About Pi Desk", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    let settingsItem = NSMenuItem(title: "Settings…", action: nil, keyEquivalent: ",")
    settingsItem.target = MenuActions.shared
    settingsItem.action = #selector(MenuActions.openSettings)
    appMenu.addItem(settingsItem)
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "Hide Pi Desk", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    appMenu.addItem(withTitle: "Quit Pi Desk", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appMenuItem.submenu = appMenu
    mainMenu.addItem(appMenuItem)

    let viewMenuItem = NSMenuItem()
    let viewMenu = NSMenu(title: "View")
    let terminalItem = NSMenuItem(title: "Toggle Terminal", action: nil, keyEquivalent: "j")
    terminalItem.target = MenuActions.shared
    terminalItem.action = #selector(MenuActions.toggleTerminal)
    viewMenu.addItem(terminalItem)
    let reloadItem = NSMenuItem(title: "Reload Sessions", action: nil, keyEquivalent: "r")
    reloadItem.target = MenuActions.shared
    reloadItem.action = #selector(MenuActions.reloadSessions)
    viewMenu.addItem(reloadItem)
    let packagesItem = NSMenuItem(title: "Packages…", action: nil, keyEquivalent: "p")
    packagesItem.keyEquivalentModifierMask = [.command, .shift]
    packagesItem.target = MenuActions.shared
    packagesItem.action = #selector(MenuActions.openPackages)
    viewMenu.addItem(packagesItem)

    let newSessionItem = NSMenuItem(title: "New Session", action: nil, keyEquivalent: "n")
    newSessionItem.target = MenuActions.shared
    newSessionItem.action = #selector(MenuActions.newSession)
    viewMenu.addItem(newSessionItem)
    viewMenuItem.submenu = viewMenu
    mainMenu.addItem(viewMenuItem)

    NSApplication.shared.mainMenu = mainMenu
    MenuActions.shared.store = store
}

@MainActor
final class MenuActions: NSObject {
    static let shared = MenuActions()
    weak var store: AppStore?

    @objc func openSettings() { store?.showSettings = true }
    @objc func openPackages() { store?.showPackages = true }
    @objc func toggleTerminal() { store?.showTerminal.toggle() }
    @objc func reloadSessions() { store?.refreshSessions() }
    @objc func newSession() { store?.startNewSession() }
}

/// Assigns one AppKit tooltip per toolbar item, in the order the SwiftUI items
/// were declared (system items are skipped).
@MainActor
func installToolbarTips(window: NSWindow, attempt: Int = 0) {
    guard let toolbar = window.toolbar else { return }
    let tips = [
        "New session (⌘N)",
        "Toggle terminal (⌘J)",
        "Reload session list (⌘R)",
        "Packages (⇧⌘P)",
        "Settings (⌘,)",
    ]
    let ours = toolbar.items.filter { item in
        let id = item.itemIdentifier.rawValue
        return !id.hasPrefix("com.apple.") && !id.hasPrefix("NSToolbar")
    }
    for (item, tip) in zip(ours, tips) {
        item.toolTip = tip
    }
    if ours.count < tips.count, attempt < 6 {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            installToolbarTips(window: window, attempt: attempt + 1)
        }
    }
}

/// A SwiftUI sheet is its own window and swallows the ⌘Q key equivalent, so the
/// app menu's Quit never fires while one is open (Settings, fork, preview,
/// extension dialog). Handle it directly.
@MainActor
func installQuitMonitor(onForceQuit: @escaping () -> Void) {
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        let isQuit = event.modifierFlags.contains(.command)
            && event.charactersIgnoringModifiers?.lowercased() == "q"
        guard isQuit else { return event }

        NSApp.terminate(nil)
        // A key SwiftUI sheet swallows the termination request, so make sure the
        // process really goes away — and stop pi first so no orphan keeps the
        // session lock.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            onForceQuit()
            exit(0)
        }
        return nil
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let onReady: () -> Void
    private let onShutdown: () -> Void

    init(onReady: @escaping () -> Void, onShutdown: @escaping () -> Void = {}) {
        self.onReady = onReady
        self.onShutdown = onShutdown
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Stop the pi child too, otherwise it lingers and keeps the session lock.
        onShutdown()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { self.onReady() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
