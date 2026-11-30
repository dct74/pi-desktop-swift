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

        // Anchored to the pointer, not the view: SwiftUI's `.global` frame does not
        // map cleanly onto window coordinates for toolbar content, and a
        // pointer-anchored tip behaves identically whether the pointer arrived from
        // afar or slid over from the neighbouring icon.
        _ = anchor
        let pointer = NSEvent.mouseLocation
        // 52pt clears a toolbar button (52pt tall) so the tip sits under the icon
        // instead of on top of it, while staying close for small controls.
        var origin = NSPoint(x: pointer.x - size.width / 2, y: pointer.y - size.height - 52)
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
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: TipFrameKey.self, value: proxy.frame(in: .global))
                }
            )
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
