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

    /// `anchor` is the hovered view's frame in window coordinates (SwiftUI's
    /// `.global` space). The tip is centred underneath it, so it lands in the same
    /// spot whether the pointer arrived from far away or slid over from the
    /// neighbouring icon.
    func schedule(_ text: String, anchor: NSRect?) {
        cancel()
        guard !text.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.show(text: text, anchor: anchor)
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

    private func show(text: String, anchor: NSRect?) {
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

        // Anchored to the hovered view (its rect in screen coordinates), not to the
        // pointer: hovering a toolbar icon from below and from the side used to place the
        // tip at two different heights, because the pointer sits in a different spot.
        let pointer = NSEvent.mouseLocation
        let target = anchor ?? NSRect(x: pointer.x, y: pointer.y, width: 0, height: 0)
        var origin = NSPoint(
            x: target.midX - size.width / 2,
            y: target.minY - size.height - 6
        )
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
///
/// The hovered frame is captured through a preference because the hover has to be
/// attached to the content itself — a transparent background does not receive
/// hover events.
struct Tip: ViewModifier {
    let text: String
    @StateObject private var box = TipFrameBox()

    func body(content: Content) -> some View {
        content
            // AppKit rect, not SwiftUI's `.global`: only this one maps cleanly onto
            // screen coordinates for toolbar content.
            .background(TipAnchorReporter { box.screenRect = $0 })
            .onPreferenceChange(TipFrameKey.self) { frame in
                box.frame = frame
            }
            .onHover { inside in
                let frame = box.frame
                Task { @MainActor in
                    if inside {
                        TooltipPresenter.shared.schedule(text, anchor: frame)
                    } else {
                        TooltipPresenter.shared.cancel()
                    }
                }
            }
    }
}

final class TipFrameBox: ObservableObject {
    @Published var frame: CGRect = .zero
    /// Hovered view's rect in screen coordinates, supplied by `TipAnchorReporter`.
    var screenRect: NSRect = .zero
}

/// Reports the rect of the view it is attached to, in screen coordinates, whenever that
/// rect changes. Used to place tooltips in a fixed spot.
struct TipAnchorReporter: NSViewRepresentable {
    let onRect: (NSRect) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = View()
        view.onRect = onRect
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? View)?.onRect = onRect
        (nsView as? View)?.report()
    }

    final class View: NSView {
        var onRect: ((NSRect) -> Void)?

        override func layout() {
            super.layout()
            report()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }

        func report() {
            guard let window, !isHiddenOrHasHiddenAncestor else { return }
            let inWindow = convert(bounds, to: nil)
            onRect?(window.convertToScreen(inWindow))
        }
    }
}

struct TipFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

extension View {
    /// Own tooltip; avoids AppKit's double-anchored `.help()` behaviour.
    func tip(_ text: String) -> some View {
        modifier(Tip(text: text))
    }
}
