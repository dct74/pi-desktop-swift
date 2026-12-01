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
    }

    /// `retries` covers the case where the content height is still changing while a
    /// reply streams in.
    func pinToBottom(retries: Int = 1) {
        apply()
        guard retries > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.pinToBottom(retries: retries - 1)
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
