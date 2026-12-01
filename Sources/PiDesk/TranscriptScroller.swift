import AppKit

/// Pins the transcript to the bottom using AppKit geometry.
///
/// `ScrollViewReader.scrollTo` was unreliable here: when the target row had not been
/// materialised yet (or right after the transcript was replaced) it jumped to a bogus
/// offset, leaving the visible area empty until the user scrolled — and a lazy list
/// keeps most rows unmaterialised by design. Moving the clip view cannot produce those
/// offsets, so it always lands on the newest content.
@MainActor
final class TranscriptScroller {
    static let shared = TranscriptScroller()

    weak var scrollView: NSScrollView?

    func adopt(_ scrollView: NSScrollView) {
        self.scrollView = scrollView
        pinToBottom()
    }

    /// The document height is only known for the rows SwiftUI has laid out, and that
    /// keeps growing for a while after a transcript is loaded (hundreds of rows). Pin a
    /// few times with widening gaps instead of once: opening a long session used to stop
    /// somewhere above the end.
    private static let retryDelays: [Double] = [0.05, 0.15, 0.3, 0.6, 1.0, 1.5]

    func pinToBottom() {
        apply()
        for delay in Self.retryDelays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.apply()
            }
        }
    }

    private func apply() {
        guard let scrollView, let document = scrollView.documentView else { return }
        scrollView.layoutSubtreeIfNeeded()
        document.layoutSubtreeIfNeeded()
        let clip = scrollView.contentView
        let maxY = max(0, document.frame.height - clip.bounds.height)
        // SwiftUI's hosting document view is flipped, so "bottom" is y = maxY.
        let y = document.isFlipped ? maxY : 0
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
    }
}
