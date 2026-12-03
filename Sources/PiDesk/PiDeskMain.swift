import AppKit
import PiDeskCore
import SwiftUI

@MainActor
enum PiDeskMain {
    static func run() {
        Perf.begin()
        Perf.mark("run.enter")
        Perf.logLaunchContext()
        Perf.startMainThreadWatchdog()
        // AppKit waits 1s before showing a tooltip by default; this makes the
        // .help() tips appear almost immediately.
        UserDefaults.standard.set(150, forKey: "NSInitialToolTipDelay")

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)

        Perf.mark("before store")
        let store = AppStore()
        Perf.mark("after store")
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
        Perf.mark("before window show")
        window.makeKeyAndOrderFront(nil)
        Perf.mark("window shown")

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
        BackgroundActivity.shared.startBase()
        WakeRefresh.install(
            onWake: { store.refreshAfterWake() },
            onActivation: { store.refreshAfterActivation() }
        )
        adoptSystemSidebarToggle(in: window)
        Perf.mark("before run loop")
        app.run()
        Perf.mark("after run loop")
    }
}

/// Adopts `NavigationSplitView`'s own sidebar-toggle toolbar item.
///
/// That item is what makes the button live on the sidebar and jump next to the traffic
/// lights when the sidebar is hidden — the behaviour every native app has. Its AppKit
/// tooltip, however, appears low and then jumps to the item, so the tooltip is cleared and
/// the label is exposed to assistive technology instead. Pi Desk draws no toggle of its own;
/// the View menu command (⌃⌘S) stays.
@MainActor
func adoptSystemSidebarToggle(in window: NSWindow) {
    func adopt() {
        guard let toolbar = window.toolbar else { return }
        // Only when the sidebar is hidden: while it is on screen the sidebar draws the
        // toggle itself, so the toolbar must not show a second one.
        let sidebarHidden = MenuActions.shared.store?.columnVisibility == .detailOnly
        for item in toolbar.items where item.itemIdentifier.rawValue.contains("toggleSidebar") {
            item.toolTip = nil
            item.label = "Show/Hide Sidebar"
            // `isVisible` is read-only on NSToolbarItem; hiding its view does the job and
            // survives the toolbar keeping its layout.
            item.view?.isHidden = !sidebarHidden
            item.view?.setAccessibilityLabel("Show or hide the session sidebar")
            item.view?.setAccessibilityHelp("⌃⌘S")
        }
    }
    adopt()
    // SwiftUI rebuilds its items on every update; re-apply the label each time.
    NotificationCenter.default.addObserver(
        forName: NSWindow.didUpdateNotification,
        object: window,
        queue: .main
    ) { _ in MainActor.assumeIsolated { adopt() } }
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
    let quitItem = NSMenuItem(title: "Quit Pi Desk", action: nil, keyEquivalent: "q")
    quitItem.target = MenuActions.shared
    quitItem.action = #selector(MenuActions.quitNow)
    appMenu.addItem(quitItem)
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

    // HIG sidebars (macOS): offer Show/Hide Sidebar as a menu command, not only as a
    // toolbar button.
    let sidebarItem = NSMenuItem(title: "Show/Hide Sidebar", action: nil, keyEquivalent: "s")
    sidebarItem.keyEquivalentModifierMask = [.command, .control]
    sidebarItem.target = MenuActions.shared
    sidebarItem.action = #selector(MenuActions.toggleSidebar)
    viewMenu.addItem(sidebarItem)
    viewMenu.addItem(.separator())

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
    @objc func toggleSidebar() { store?.toggleSidebar() }
    @objc func quitNow() {
        Perf.raw("menu quit")
        performFastQuit()
    }
}

/// Set once the quit path has been entered, so a second ⌘Q cannot run it twice.
@MainActor
private var isTerminating = false

/// Quits without going through AppKit's teardown.
///
/// `NSApp.terminate` walks the whole view tree (tens of thousands of views on a long
/// transcript) before the process goes away — seconds on a busy session. A background
/// watchdog cannot cut that short either: threads stop running as soon as the teardown
/// starts (measured: a mark 20 ms after the watchdog was armed never got written). So the
/// quit path stops pi, flushes the preferences and exits directly.
@MainActor
func performFastQuit() {
    guard !isTerminating else { return }
    isTerminating = true
    let store = MenuActions.shared.store
    // A second instance with the same bundle id would keep the Dock tile alive, which is
    // indistinguishable from "the app did not exit".
    let instances = NSRunningApplication.runningApplications(
        withBundleIdentifier: Bundle.main.bundleIdentifier ?? "dev.dct74.pidesk"
    ).count
    Perf.raw("quit.begin rows=\(store?.visibleRows.count ?? -1) streaming=\(store?.isStreaming == true ? 1 : 0) instances=\(instances)")
    store?.flushPendingWrites()
    Perf.raw("quit.flushed")

    // The lease tells the offpeak runner this session is open; drop it before leaving so
    // the next off-peak window can append to the transcript right away.
    store?.removeSessionLease()
    ChildProcessRegistry.terminateAll()
    Perf.raw("quit.children")

    // Preferences and the window frame are written asynchronously.
    UserDefaults.standard.synchronize()
    Perf.raw("quit.defaults")

    // A helper process records when this one is really gone, so the log can be compared
    // with what was on screen.
    Perf.spawnDeathWatcher()

    // Tell the Dock/WindowServer to drop the tile now instead of waiting for the process
    // to disappear on its own schedule: switching the activation policy is the public way
    // to do that, and it is what made the icon linger for seconds after a hard exit.
    NSApp.setActivationPolicy(.prohibited)
    Perf.raw("quit.policyChanged")
    for window in NSApp.windows { window.orderOut(nil) }
    Perf.raw("quit.windowsHidden")
    _exit(0)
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
        Perf.raw("cmd-q received")
        onForceQuit()
        performFastQuit()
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
            _ = store.acceptSlashSelection()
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

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Perf.raw("appkit.shouldTerminate")
        // Dock → Quit, `osascript quit`, and closing the last window all arrive here.
        // AppKit's own teardown walks the whole view tree (seconds on a long transcript),
        // so every quit route goes through the fast path, not just the ⌘Q key monitor.
        // It never returns.
        performFastQuit()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        Perf.raw("appkit.willTerminate")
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
