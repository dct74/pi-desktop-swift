import AppKit
import PiDeskCore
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
        // Transparent titlebar + the strip drawn by the chat pane: an opaque
        // window titlebar would paint its own grey over the conversation instead of
        // matching its background.
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none

        // Persist the column width the user drags; restoring it happens through the
        // saved preference at construction time.
        SplitViewLayout.observeDivider(in: window) { width in
            Task { @MainActor in store.noteSidebarWidth(width) }
        }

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
        installPaletteMonitor(store: store)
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
    // Without an Edit menu the standard text shortcuts (Cmd-V, Cmd-C, Cmd-A, Cmd-Z)
    // never reach the responder chain: macOS dispatches them through these items.
    let editMenuItem = NSMenuItem()
    let editMenu = NSMenu(title: "Edit")
    editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
    redoItem.keyEquivalentModifierMask = [.command, .shift]
    editMenu.addItem(redoItem)
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editMenuItem.submenu = editMenu
    mainMenu.addItem(editMenuItem)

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

/// A SwiftUI sheet is its own window and swallows the ⌘Q key equivalent, so the
/// app menu's Quit never fires while one is open (Settings, fork, preview,
/// extension dialog). Handle it directly.
@MainActor
func installQuitMonitor(onForceQuit: @escaping () -> Void) {
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        let isQuit = event.modifierFlags.contains(.command)
            && event.charactersIgnoringModifiers?.lowercased() == "q"
        guard isQuit else { return event }

        // Stop pi off the main thread: terminate() waits for the child and would
        // otherwise stall the quit.
        DispatchQueue.global(qos: .userInitiated).async(execute: onForceQuit)
        NSApp.terminate(nil)
        // A key SwiftUI sheet can swallow the termination request, so make sure the
        // process really goes away.
        // Deliberately not on the main queue: a busy layout pass would otherwise
        // postpone the exit (the Dock icon stayed for seconds while a reply streamed).
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.2) {
            // Last resort: signal the children directly so nothing is orphaned when
            // the process disappears here.
            ChildProcessRegistry.terminateAll()
            exit(0)
        }
        return nil
    }
}

/// Arrow keys and Escape move through the `/` palette while it is showing; the text
/// field would otherwise treat them as caret movement.
@MainActor
func installPaletteMonitor(store: AppStore) {
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        // Arrow keys carry .numericPad, so only the real modifiers count.
        let modifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        guard store.isSlashPaletteVisible, event.modifierFlags.intersection(modifiers).isEmpty
        else { return event }
        switch event.keyCode {
        case 126: // up
            store.moveSlashSelection(-1)
            return nil
        case 125: // down
            store.moveSlashSelection(1)
            return nil
        case 53: // escape
            store.dismissSlashPalette()
            return nil
        case 36, 76: // return: the text field would submit the half-typed command
            store.acceptSlashSelection()
            return nil
        default:
            return event
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let onReady: () -> Void
    private let onShutdown: () -> Void

    init(onReady: @escaping () -> Void, onShutdown: @escaping () -> Void = {}) {
        self.onReady = onReady
        self.onShutdown = onShutdown
    }

    // Let Pi Desk own the layout: without this, AppKit restores the previous
    // column width and ignores the value from the preferences.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { false }

    func applicationShouldSaveSecureApplicationState(_ app: NSApplication) -> Bool { false }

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
