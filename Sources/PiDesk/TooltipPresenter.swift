import AppKit
import SwiftUI

/// Tooltips drawn by Pi Desk itself.
///
/// SwiftUI's `.help()` and `NSToolbarItem.toolTip` both delegate to AppKit, which
/// anchors a tip to the toolbar item *and* to the item's view — the result was a
/// tip that appeared low and jumped up a moment later, and after moving the tips
/// to the item they stopped showing at all. This panel is anchored where we put
/// it, appears after a short delay and disappears as soon as the pointer leaves.
@MainActor
final class TooltipPresenter {
    static let shared = TooltipPresenter()

    private var panel: NSPanel?
    private var showWork: DispatchWorkItem?
    private static let delay: TimeInterval = 0.25

    func schedule(_ text: String, anchor: NSRect? = nil) {
        cancel()
        guard !text.isEmpty else { return }
        let pointer = NSEvent.mouseLocation
        let work = DispatchWorkItem { [weak self] in
            self?.show(text: text, at: pointer, anchor: anchor)
        }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.delay, execute: work)
    }

    func cancel() {
        showWork?.cancel()
        showWork = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func show(text: String, at pointer: NSPoint, anchor: NSRect?) {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.sizeToFit()

        let padding: CGFloat = 6
        let size = NSSize(width: label.frame.width + padding * 2, height: label.frame.height + padding)
        label.frame = NSRect(x: padding, y: padding / 2, width: label.frame.width, height: label.frame.height)

        let host = NSView(frame: NSRect(origin: .zero, size: size))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96).cgColor
        host.layer?.cornerRadius = 5
        host.layer?.borderWidth = 1
        host.layer?.borderColor = NSColor.separatorColor.cgColor
        host.addSubview(label)

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.ignoresMouseEvents = true

        var origin = NSPoint(x: pointer.x - 6, y: pointer.y - size.height - 10)
        if let anchor {
            origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.minY - size.height - 6)
        }
        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
            origin.y = max(origin.y, visible.minY + 4)
        }
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

/// SwiftUI modifier: `content.tip("Copy")`.
struct Tip: ViewModifier {
    let text: String

    func body(content: Content) -> some View {
        content.onHover { inside in
            Task { @MainActor in
                if inside {
                    TooltipPresenter.shared.schedule(text)
                } else {
                    TooltipPresenter.shared.cancel()
                }
            }
        }
    }
}

extension View {
    /// Own tooltip; avoids AppKit's double-anchored `.help()` behaviour.
    func tip(_ text: String) -> some View {
        modifier(Tip(text: text))
    }
}
