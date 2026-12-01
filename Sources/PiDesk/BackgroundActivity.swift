import AppKit
import Foundation

/// Keeps the app from being throttled when it is hidden, and from letting the machine
/// idle-sleep in the middle of a run.
///
/// macOS does not suspend the process when the screen locks, but App Nap coalesces timers
/// and lowers I/O priority for an app nobody is looking at — streamed replies arrive in
/// bursts and the usage refresh stalls. `beginActivity` is the public way to say "this is
/// still doing work".
@MainActor
final class BackgroundActivity {
    static let shared = BackgroundActivity()

    private var base: NSObjectProtocol?
    private var running: NSObjectProtocol?

    /// App lifetime: no App Nap, but the machine may still sleep when idle.
    func startBase() {
        guard base == nil else { return }
        base = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Stream pi replies while the window is hidden or the screen is locked"
        )
        Perf.mark("activity.base started")
    }

    /// Held only while a turn is running: stops the machine from idle-sleeping through a
    /// long run, and releases as soon as it ends so the Mac can sleep again.
    func setRunning(_ isRunning: Bool) {
        if isRunning, running == nil {
            running = ProcessInfo.processInfo.beginActivity(
                options: .userInitiated,
                reason: "A pi turn is in progress"
            )
            Perf.mark("activity.run started")
        } else if !isRunning, let running {
            ProcessInfo.processInfo.endActivity(running)
            self.running = nil
            Perf.mark("activity.run ended")
        }
    }
}

/// Refresh after the display wakes or the screen is unlocked: the run kept going while
/// nobody was watching, and the transcript can be far behind.
@MainActor
enum WakeRefresh {
    static func install(
        onWake: @escaping @MainActor () -> Void,
        onActivation: @escaping @MainActor () -> Void
    ) {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Perf.mark("wake \(name.rawValue)")
                MainActor.assumeIsolated { onWake() }
            }
        }
        // Screen unlock has no first-class notification; this distributed one is what
        // other apps use for the same purpose.
        DistributedNotificationCenter.default().addObserver(
            forName: .init("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { _ in
            Perf.mark("wake unlock")
            MainActor.assumeIsolated { onWake() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { onActivation() }
        }
    }
}
