import AppKit
import SwiftUI
import PiDeskCore

/// `NavigationSplitView` does not persist the column width the user dragged, and
/// `navigationSplitViewColumnWidth(ideal:)` only matters before AppKit restores its
/// own state. So the divider is positioned through AppKit and its moves are
/// reported back to the preferences.
@MainActor
enum SplitViewLayout {
    /// `NavigationSplitView` does not persist a dragged column width, so divider
    /// moves are reported back to the preferences. Restoring is left to SwiftUI's
    /// `navigationSplitViewColumnWidth(ideal:)`, which reads the saved value at
    /// construction time.
    static func observeDivider(in window: NSWindow, onWidthChange: @escaping (Double) -> Void, attempt: Int = 0) {
        guard let split = findSplitView(window.contentView) else {
            if attempt < 10 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    observeDivider(in: window, onWidthChange: onWidthChange, attempt: attempt + 1)
                }
            }
            return
        }

        NotificationCenter.default.addObserver(
            forName: NSSplitView.didResizeSubviewsNotification,
            object: split,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                // The session column is the one whose origin is the split view's
                // leading edge, not the detail column beside it.
                guard let sidebar = split.subviews
                    .compactMap({ $0 as? NSView })
                    .filter({ $0.frame.minX <= 1 })
                    .max(by: { $0.frame.width < $1.frame.width })
                else { return }
                onWidthChange(Double(sidebar.frame.width))
            }
        }
    }

    private static func findSplitView(_ view: NSView?) -> NSSplitView? {
        guard let view else { return nil }
        if let split = view as? NSSplitView, split.isVertical, split.subviews.count > 1 {
            return split
        }
        for subview in view.subviews {
            if let found = findSplitView(subview) { return found }
        }
        return nil
    }
}
