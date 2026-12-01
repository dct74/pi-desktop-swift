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
    /// Called with the enclosing scroll view once it exists.
    var onResolve: ((NSScrollView) -> Void)?

    func makeNSView(context: Context) -> NSView {
        let view = ProbeView()
        view.background = background
        view.knob = knob
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let probe = nsView as? ProbeView else { return }
        probe.background = background
        probe.knob = knob
        probe.onResolve = onResolve
        probe.apply()
    }

    final class ProbeView: NSView {
        var background: NSColor = .windowBackgroundColor
        var knob: NSColor = .tertiaryLabelColor
        var onResolve: ((NSScrollView) -> Void)?
        private var styled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The scroll view only exists once SwiftUI has laid the content out.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        func apply() {
            guard !styled, let scrollView = enclosingScrollView() else { return }
            ScrollStyler.apply(to: scrollView, background: background, knob: knob)
            onResolve?(scrollView)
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
    /// Scroll views already configured; SwiftUI asks on every update and re-writing the
    /// scroller properties makes the knob flicker.
    private static var styled = Set<ObjectIdentifier>()

    static func apply(to scrollView: NSScrollView, background: NSColor, knob: NSColor) {
        let identity = ObjectIdentifier(scrollView)
        if reported.insert(identity).inserted {
            NSLog("PiDesk: themed scroll area applied to \(type(of: scrollView))")
        }
        // Only touch the scroll view's configuration the first time: assigning these on
        // every SwiftUI update re-lays the scroller out and makes it blink mid-scroll.
        guard styled.insert(identity).inserted else {
            (scrollView.verticalScroller as? ThemedScroller)?.attach(to: scrollView)
            return
        }
        scrollView.scrollerStyle = .legacy
        // Transparent strip: whatever the container paints (solid colour or a
        // material) shows through, so the track can never drift from the list
        // background. Painting it ourselves mismatch as soon as the list uses a
        // material or a slightly different system colour.
        scrollView.drawsBackground = false
        // Without this the scroll view hides scrollers when idle, which would
        // also hide the track we deliberately match to the background.
        scrollView.autohidesScrollers = false
        scrollView.hasVerticalScroller = true

        _ = background
        let vertical = scrollView.verticalScroller as? ThemedScroller ?? {
            let scroller = ThemedScroller()
            scrollView.verticalScroller = scroller
            return scroller
        }()
        vertical.trackColor = background
        vertical.knobColor = knob
        vertical.attach(to: scrollView)

        if scrollView.hasHorizontalScroller {
            let horizontal = scrollView.horizontalScroller as? ThemedScroller ?? {
                let scroller = ThemedScroller()
                scrollView.horizontalScroller = scroller
                return scroller
            }()
            horizontal.trackColor = background
            horizontal.knobColor = knob
            horizontal.attach(to: scrollView)
        }
    }
}

/// Track = container background (always drawn, so the strip never shows the
/// scroll view's own white behind it), knob = contrasting tone that fades in
/// while scrolling and back out 0.9s after the last event.
final class ThemedScroller: NSScroller {
    var trackColor: NSColor = .windowBackgroundColor
    var knobColor: NSColor = .tertiaryLabelColor

    private var knobAlpha: CGFloat = 0
    private var fadeTimer: Timer?
    private var hideWorkItem: DispatchWorkItem?
    private static let fadeDelay: TimeInterval = 0.9
    private let testMode = ProcessInfo.processInfo.environment["PIDESK_SCROLLER_TEST"] == "1"

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        knobAlpha = testMode ? 1 : 0
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        knobAlpha = testMode ? 1 : 0
    }

    private var observing = false
    private weak var owner: NSScrollView?

    /// Scoped to one scroll view: observing with `object: nil` made scrolling the
    /// sidebar reveal the transcript's scroller as well.
    func attach(to scrollView: NSScrollView) {
        owner = scrollView
        guard !observing else { return }
        observing = true
        for (name, object) in [
            (NSScrollView.didLiveScrollNotification, scrollView as Any),
            (NSScrollView.didEndLiveScrollNotification, scrollView as Any),
            (NSView.boundsDidChangeNotification, scrollView.contentView as Any),
        ] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleScrollActivity),
                name: name,
                object: object
            )
        }
    }

    @objc private func handleScrollActivity(_ notification: Notification) {
        guard !testMode else { return }
        revealKnob()
    }

    private func revealKnob() {
        hideWorkItem?.cancel()
        // Restarting the 60 fps timer for every scroll notification redrew the scroller
        // dozens of times a second; when it is already visible only the deadline matters.
        if knobAlpha < 1 { animateKnob(to: 1) }
        let work = DispatchWorkItem { [weak self] in
            self?.animateKnob(to: 0)
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeDelay, execute: work)
    }

    private func animateKnob(to target: CGFloat) {
        fadeTimer?.invalidate()
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            let step: CGFloat = target > self.knobAlpha ? 0.18 : -0.12
            self.knobAlpha = min(max(self.knobAlpha + step, 0), 1)
            self.needsDisplay = true
            if abs(self.knobAlpha - target) < 0.01 {
                self.knobAlpha = target
                self.needsDisplay = true
                timer.invalidate()
                self.fadeTimer = nil
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Fill the strip ourselves instead of relying on what is behind it: with a
        // transparent scroller every scroll redraw exposed the view underneath, which
        // flickers while the content moves. The colour is the container's own.
        trackColor.setFill()
        dirtyRect.fill()
        drawKnob()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        // Intentionally empty — see draw(_:).
    }

    override func drawKnob() {
        guard knobAlpha > 0.01 else { return }
        let knobRect = rect(for: .knob)
        guard knobRect.width > 0, knobRect.height > 0 else { return }
        // ~1/3 narrower than the system knob: the track still reserves the full
        // scroller width, but it is painted in the container colour so only the
        // slim knob reads as a scrollbar.
        let inset = knobRect.width > knobRect.height
            ? knobRect.insetBy(dx: 5, dy: 1)
            : knobRect.insetBy(dx: 1, dy: 5)
        let radius = min(inset.width, inset.height) / 2
        let path = NSBezierPath(roundedRect: inset, xRadius: radius, yRadius: radius)
        knobColor.withAlphaComponent(knobAlpha).setFill()
        path.fill()
    }
}
