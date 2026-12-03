import AppKit
import SwiftUI
import Testing
@testable import PiDesk

/// A paragraph with a link, set up the way `LinkTextView` lays it out.
private func linkParagraph(_ text: String, size: CGFloat = 12.5) -> NSAttributedString {
    let mutable = NSMutableAttributedString(string: text)
    let full = NSRange(location: 0, length: mutable.length)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = AppFont.chatLineSpacing(size)
    mutable.addAttributes([
        .font: AppFont.nsChatFont(size: size),
        .paragraphStyle: paragraph,
    ], range: full)
    if let link = text.range(of: "here") {
        mutable.addAttribute(.link, value: "https://example.com", range: NSRange(link, in: text))
    }
    return mutable
}

/// Lays the same text out in a text system the measurer does not own, so the test can see
/// where the last line really ends.
private func referenceLayout(_ text: NSAttributedString, width: CGFloat) -> NSRect {
    let storage = NSTextStorage()
    let layoutManager = NSLayoutManager()
    let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
    storage.addLayoutManager(layoutManager)
    layoutManager.addTextContainer(container)
    storage.setAttributedString(text)
    layoutManager.ensureLayout(for: container)
    return layoutManager.usedRect(for: container)
}

@Suite("link paragraph height")
@MainActor
struct LinkParagraphHeightTests {
    private let body = String(
        repeating: "a paragraph with a link in it that has to wrap, ",
        count: 6
    ) + "here it is."

    @Test("the measured height covers the last line at several widths")
    func coversLastLine() {
        let text = linkParagraph(body)
        let measurer = LinkTextMeasurer()
        for width in [120.0, 240.0, 400.0, 900.0] {
            let used = referenceLayout(text, width: width)
            let height = measurer.height(of: text, width: width, inset: .zero)
            #expect(height >= used.maxY, "width \(width): \(height) misses ink ending at \(used.maxY)")
            #expect(height == ceil(used.maxY), "width \(width): \(height) is not the rounded bottom edge")
        }
    }

    @Test("a narrower width needs more height")
    func narrowerWrapsTaller() {
        let text = linkParagraph(body)
        let measurer = LinkTextMeasurer()
        let wide = measurer.height(of: text, width: 900, inset: .zero)
        let narrow = measurer.height(of: text, width: 240, inset: .zero)
        #expect(narrow > wide)
    }

    @Test("the text container inset is added on both sides")
    func countsInset() {
        let text = linkParagraph(body)
        let measurer = LinkTextMeasurer()
        let inset = NSSize(width: 0, height: 3)
        let used = referenceLayout(text, width: 240)
        #expect(measurer.height(of: text, width: 240, inset: .zero) == ceil(used.maxY))
        #expect(measurer.height(of: text, width: 240, inset: inset) == ceil(used.maxY + inset.height * 2))
    }

    @Test("re-measuring after the text changes follows the new text")
    func remeasuresAfterTextChange() {
        let measurer = LinkTextMeasurer()
        let short = measurer.height(of: linkParagraph("short here"), width: 240, inset: .zero)
        let long = measurer.height(of: linkParagraph(body), width: 240, inset: .zero)
        let shortAgain = measurer.height(of: linkParagraph("short here"), width: 240, inset: .zero)
        #expect(long > short)
        #expect(shortAgain == short)
    }
}

@Suite("link paragraph layout")
@MainActor
struct LinkParagraphLayoutTests {
    private let paragraph = "Everything after this paragraph has to start below it: "
        + "[the log](https://example.com/build.log) holds the full output "
        + "and the exact command line that was used, so the paragraph wraps over "
        + "several lines and needs more than one row of height."

    /// The transcript lays link paragraphs out in a `ScrollView`/`VStack` inside a window.
    /// SwiftUI asks for a height at widths it never gives the view (a 10pt minimum probe,
    /// the ideal width), and a view that lays itself out at one of those probe widths draws
    /// more lines than its frame has room for, over the paragraph below it.
    @Test("a hosted link paragraph never draws past its frame")
    func inkFitsFrame() {
        let root = ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(0..<4, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("PI").font(.system(size: 10.5)).foregroundStyle(.secondary)
                        LinkTextView(markdown: paragraph, size: 12.5, weight: .regular, color: .primary)
                    }
                    .padding(.vertical, 2)
                }
                Color.clear.frame(height: 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }

        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: true
        )
        window.contentView = hosting

        for width in [1080.0, 900.0, 640.0, 1080.0] {
            window.setContentSize(NSSize(width: width, height: 600))
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()

            let textViews = allTextViews(in: hosting)
            #expect(textViews.count == 4, "pane \(width) built \(textViews.count) text views")
            for textView in textViews {
                textView.layoutManager?.ensureLayout(for: textView.textContainer!)
                let used = textView.layoutManager?.usedRect(for: textView.textContainer!) ?? .zero
                let needed = used.maxY + textView.textContainerInset.height * 2
                #expect(
                    textView.frame.height >= needed - 0.5,
                    "pane \(width): frame \(textView.frame.height) is shorter than the \(needed) it draws"
                )
                let containerWidth = textView.textContainer?.containerSize.width ?? 0
                #expect(
                    abs(containerWidth - textView.frame.width) < 0.5,
                    "pane \(width): container \(containerWidth) does not follow frame \(textView.frame.width)"
                )
            }
        }
    }

    private func allTextViews(in view: NSView) -> [NSTextView] {
        var found: [NSTextView] = []
        if let textView = view as? NSTextView { found.append(textView) }
        for subview in view.subviews { found += allTextViews(in: subview) }
        return found
    }
}
