import AppKit
import PiDeskCore

/// Holds the transcript's scroll view so the app can tell whether it is at the end.
///
/// Reading only: moving the clip view directly left SwiftUI's lazy stack rendering stale
/// rows (the pane went white), so the actual scrolling goes through `scrollPosition`.
@MainActor
final class TranscriptProbe {
    static let shared = TranscriptProbe()

    private weak var scrollView: NSScrollView?
    private var topObserver: NSObjectProtocol?
    /// Called when the transcript is scrolled to (or near) its top, so the list can page in
    /// earlier entries. A button's `onAppear` cannot do this: inside a non-lazy stack it
    /// fires for offscreen rows too, which loaded a page nobody asked for on every open.
    var onReachTop: (() -> Void)?

    func adopt(_ scrollView: NSScrollView) {
        self.scrollView = scrollView
        guard topObserver == nil else { return }
        scrollView.contentView.postsBoundsChangedNotifications = true
        topObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.state?.origin ?? 1 < 24 else { return }
                self.onReachTop?()
            }
        }
    }

    /// nil when the scroll view is not known yet.
    var state: (origin: CGFloat, maxY: CGFloat)? {
        guard let scrollView, let document = scrollView.documentView else { return nil }
        let clip = scrollView.contentView
        return (clip.bounds.origin.y, max(0, document.frame.height - clip.bounds.height))
    }

}
