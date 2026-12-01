import AppKit

/// Holds the transcript's scroll view so the app can tell whether it is at the end.
///
/// Reading only: moving the clip view directly left SwiftUI's lazy stack rendering stale
/// rows (the pane went white), so the actual scrolling goes through `scrollPosition`.
@MainActor
final class TranscriptProbe {
    static let shared = TranscriptProbe()

    private weak var scrollView: NSScrollView?

    func adopt(_ scrollView: NSScrollView) {
        self.scrollView = scrollView
    }

    /// nil when the scroll view is not known yet.
    var state: (origin: CGFloat, maxY: CGFloat)? {
        guard let scrollView, let document = scrollView.documentView else { return nil }
        let clip = scrollView.contentView
        return (clip.bounds.origin.y, max(0, document.frame.height - clip.bounds.height))
    }

    /// Tolerance covers the content's bottom padding: `scrollTo` anchors the sentinel,
    /// not the document edge, so the clip stops a few points early.
    var isAtBottom: Bool {
        guard let state else { return false }
        return state.origin >= state.maxY - 40
    }
}
