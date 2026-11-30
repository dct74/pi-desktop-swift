import AppKit
import SwiftUI

/// Gives SwiftUI scroll views a scroller that blends in: the track is painted in
/// the container's own background colour (not a translucent overlay) and the knob
/// uses a contrasting tone. The scroller only shows while the view is scrolling
/// and fades out ~0.9s after the last scroll event; it starts hidden.
///
/// SwiftUI has no API for any of this, so the enclosing NSScrollView is located
/// from inside the content and reconfigured.
struct ThemedScrollArea: NSViewRepresentable {
    let background: NSColor
    let knob: NSColor

    func makeNSView(context: Context) -> NSView {
        let view = ProbeView()
        view.background = background
        view.knob = knob
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let probe = nsView as? ProbeView else { return }
        probe.background = background
        probe.knob = knob
        probe.apply()
    }

    final class ProbeView: NSView {
        var background: NSColor = .windowBackgroundColor
        var knob: NSColor = .tertiaryLabelColor
        private var styled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The scroll view only exists once SwiftUI has laid the content out.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        func apply() {
            guard let scrollView = enclosingScrollView() else { return }
            ScrollStyler.apply(to: scrollView, background: background, knob: knob)
            styled = true
        }

        private func enclosingScrollView() -> NSScrollView? {
            var current: NSView? = superview
            while let view = current {
                if let scrollView = view as? NSScrollView { return scrollView }
                current = view.superview
            }
            return nil
        }
    }
}

enum ScrollStyler {
    private static var reported = Set<ObjectIdentifier>()

    static func apply(to scrollView: NSScrollView, background: NSColor, knob: NSColor) {
        if reported.insert(ObjectIdentifier(scrollView)).inserted {
            NSLog("PiDesk: themed scroll area applied to \(type(of: scrollView))")
        }
        scrollView.scrollerStyle = .legacy
        scrollView.drawsBackground = true
        scrollView.backgroundColor = background
        // Without this the scroll view hides scrollers when idle, which would
        // also hide the track we deliberately match to the background.
        scrollView.autohidesScrollers = false
        scrollView.hasVerticalScroller = true

        let vertical = scrollView.verticalScroller as? ThemedScroller ?? {
            let scroller = ThemedScroller()
            scrollView.verticalScroller = scroller
            return scroller
        }()
        vertical.trackColor = background
        vertical.knobColor = knob
        vertical.applyAutoHide()

        if scrollView.hasHorizontalScroller {
            let horizontal = scrollView.horizontalScroller as? ThemedScroller ?? {
                let scroller = ThemedScroller()
                scrollView.horizontalScroller = scroller
                return scroller
            }()
            horizontal.trackColor = background
            horizontal.knobColor = knob
            horizontal.applyAutoHide()
        }
    }
}

/// Track = container background, knob = contrasting tone, and the whole thing is
/// only visible while the user is scrolling.
final class ThemedScroller: NSScroller {
    var trackColor: NSColor = .windowBackgroundColor
    var knobColor: NSColor = .tertiaryLabelColor

    private var hideWorkItem: DispatchWorkItem?
    private static let fadeDelay: TimeInterval = 0.9

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        let alwaysVisible = ProcessInfo.processInfo.environment["PIDESK_SCROLLER_TEST"] == "1"
        layer?.opacity = alwaysVisible ? 1 : 0
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.opacity = 0
    }

    private var observing = false

    func applyAutoHide() {
        guard !observing else { return }
        observing = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollActivity),
            name: NSScrollView.didLiveScrollNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollActivity),
            name: NSScrollView.didEndLiveScrollNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollActivity),
            name: NSView.boundsDidChangeNotification,
            object: nil
        )
    }

    @objc private func handleScrollActivity(_ notification: Notification) {
        reveal()
    }

    private func reveal() {
        if ProcessInfo.processInfo.environment["PIDESK_SCROLLER_TEST"] == "1" { return }
        hideWorkItem?.cancel()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            animator().alphaValue = 1
        }
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                self?.animator().alphaValue = 0
            }
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeDelay, execute: work)
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        trackColor.setFill()
        slotRect.fill()
    }

    override func drawKnob() {
        let knobRect = rect(for: .knob)
        guard knobRect.width > 0, knobRect.height > 0 else { return }
        let inset = knobRect.width > knobRect.height
            ? knobRect.insetBy(dx: 3, dy: 1)
            : knobRect.insetBy(dx: 1, dy: 3)
        let radius = min(inset.width, inset.height) / 2
        let path = NSBezierPath(roundedRect: inset, xRadius: radius, yRadius: radius)
        knobColor.setFill()
        path.fill()
    }
}
