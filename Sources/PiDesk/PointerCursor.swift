import AppKit
import SwiftUI

/// Turns the pointer into the pointing hand over a clickable element.
///
/// SwiftUI's `.onHover` + `NSCursor.push()/pop()` goes out of balance as soon as an exit
/// event is missed (the cursor then stays a hand over the whole window). A cursor rect is
/// owned by the view and reset by AppKit, so it cannot drift. It reports no hit, so clicks
/// and hover handling pass straight through to the content underneath.
struct PointerCursor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Area() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Area: NSView {
        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .pointingHand)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension View {
    /// Marks the view as clickable by cursor alone. No layout or hit-testing change.
    func pointerCursor() -> some View {
        overlay(PointerCursor())
    }
}
