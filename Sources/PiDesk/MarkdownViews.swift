import AppKit
import SwiftUI
import PiDeskCore

// The Command Line Tools toolchain ships no SwiftUIMacros plugin, so `@State` is
// unavailable; transient UI state (copied flag, expansion) lives in AppStore.

// MARK: - Markdown

struct MarkdownText: View {
    let text: String
    let store: AppStore
    /// Identify this block so "Copied" feedback only shows on the block clicked.
    let ownerId: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(MarkdownSplitter.split(text).enumerated()), id: \.offset) { index, block in
                blockView(block, index: index)
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock, index: Int) -> some View {
        switch block {
        case let .prose(content):
            InlineMarkdownText(markdown: content)

        case let .heading(level, content):
            InlineMarkdownText(markdown: content, weight: .semibold, size: Self.headingSize(level))
                .padding(.top, level <= 2 ? 4 : 2)

        case let .bullet(content):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•").foregroundStyle(.secondary)
                InlineMarkdownText(markdown: content)
            }
            .padding(.leading, 4)

        case let .numbered(marker, content):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("\(marker).").foregroundStyle(.secondary).monospacedDigit()
                InlineMarkdownText(markdown: content)
            }
            .padding(.leading, 4)

        case let .quote(content):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.secondary.opacity(0.35))
                    .frame(width: 2)
                InlineMarkdownText(markdown: content, color: .secondary)
            }
            .padding(.vertical, 1)

        case let .table(header, rows):
            MarkdownTable(header: header, rows: rows)

        case let .code(language, code):
            CodeBlockView(
                language: language,
                code: code,
                identifier: "\(ownerId)-\(index)",
                store: store
            )
        }
    }

    /// Parsing is memoised: the transcript asks again on every layout pass, and scrolling
    /// re-lays every visible row.
    private static let parseCache = ParseCache<NSAttributedString>(limit: 400)

    static func attributed(_ markdown: String) -> AttributedString {
        if let cached = parseCache.value(markdown) {
            return AttributedString(cached)
        }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        let parsed = (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
        parseCache.store(NSAttributedString(parsed), for: markdown)
        return parsed
    }

    private static func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 16
        case 2: return 14.5
        case 3: return 13.5
        default: return 12.5
        }
    }
}

/// Renders inline markdown (bold, italic, code, links). Paragraphs that contain
/// links go through AppKit so the pointer turns into a pointing hand over the
/// link and clicking opens it; plain paragraphs stay in SwiftUI for speed.
struct InlineMarkdownText: View {
    let markdown: String
    var weight: Font.Weight = .regular
    var size: CGFloat = 12.5
    var color: Color = .primary

    var body: some View {
        if containsLink {
            LinkTextView(markdown: markdown, size: size, weight: weight, color: color)
        } else {
            Text(MarkdownText.attributed(markdown))
                .textSelection(.enabled)
                .font(AppFont.chat(size, weight: weight))
                .lineSpacing(AppFont.chatLineSpacing(size))
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var containsLink: Bool {
        MarkdownText.attributed(markdown).runs.contains { $0.link != nil }
    }
}

/// NSTextView-backed text: AppKit gives link clicks and the pointing-hand cursor
/// for free, which SwiftUI `Text` does not.
struct LinkTextView: NSViewRepresentable {
    let markdown: String
    let size: CGFloat
    let weight: Font.Weight
    let color: Color

    /// Owns the throwaway text system `sizeThatFits` measures with, one per view. The last
    /// measurement is kept: SwiftUI asks for a height on every layout pass, and rebuilding
    /// the attributed string plus a full text layout each time is what made scrolling a long
    /// transcript expensive.
    final class Coordinator {
        private let measurer = LinkTextMeasurer()
        private var cache: (markdown: String, width: CGFloat, height: CGFloat)?

        func height(
            markdown: String,
            width: CGFloat,
            inset: NSSize,
            build: () -> NSAttributedString
        ) -> CGFloat {
            if let cache, cache.markdown == markdown, cache.width == width { return cache.height }
            let height = measurer.height(of: build(), width: width, inset: inset)
            cache = (markdown, width, height)
            return height
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSTextView {
        let textView = LinkTextViewClass()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        return textView
    }

    func updateNSView(_ textView: NSTextView, context: Context) {
        textView.textStorage?.setAttributedString(attributed())
        textView.invalidateIntrinsicContentSize()
        // Cursor rects are computed from the text storage: without this the ones AppKit
        // registered before the text arrived stay empty and the links show an arrow.
        textView.window?.invalidateCursorRects(for: textView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        // Measured on a scratch text system, never on `nsView`: SwiftUI also asks for a
        // height at widths it never gives the view (a 10pt minimum probe, the ideal width),
        // and writing that width into the view's own text container left it wrapping there
        // while the frame kept the height measured for the real width — the extra lines were
        // then drawn over the paragraph below.
        let height = context.coordinator.height(
            markdown: markdown,
            width: width,
            inset: nsView.textContainerInset,
            build: { attributed() }
        )
        return CGSize(width: width, height: height)
    }

    private func attributed() -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: NSAttributedString(MarkdownText.attributed(markdown)))
        // AppKit side of the link paragraphs: honour the chat font settings too.
        let font = AppFont.nsChatFont(size: size, weight: weight.nsWeight)
        let full = NSRange(location: 0, length: mutable.length)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = AppFont.chatLineSpacing(size)
        mutable.addAttributes([
            .font: font,
            .foregroundColor: NSColor(color),
            .paragraphStyle: paragraph,
        ], range: full)

        mutable.enumerateAttribute(.link, in: full, options: []) { value, range, _ in
            guard value != nil else { return }
            mutable.addAttributes([
                .foregroundColor: NSColor.linkColor,
                .underlineStyle: 0,
            ], range: range)
        }
        return mutable
    }
}

/// Height a link paragraph needs at a given width.
///
/// Kept out of the view: SwiftUI asks for heights at widths it may not use, so the
/// measuring layout must not be the layout on screen.
final class LinkTextMeasurer {
    private let storage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))

    init() {
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
    }

    func height(of text: NSAttributedString, width: CGFloat, inset: NSSize) -> CGFloat {
        storage.setAttributedString(text)
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        // `usedRect` does not have to start at the container top, so its height alone can
        // miss the first line's offset; take the bottom edge instead.
        let used = layoutManager.usedRect(for: container)
        return ceil(used.maxY + inset.height * 2)
    }
}

private final class LinkTextViewClass: NSTextView {
    private var linkTracking: NSTrackingArea?

    /// Cursor rects alone were not reliable inside the SwiftUI host, so the cursor is also
    /// driven from the pointer position.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let linkTracking { removeTrackingArea(linkTracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        linkTracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        applyCursor(at: convert(event.locationInWindow, from: nil))
        super.mouseMoved(with: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        applyCursor(at: convert(event.locationInWindow, from: nil))
    }

    private func applyCursor(at point: NSPoint) {
        if link(at: point) {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.iBeam.set()
        }
    }

    private func link(at point: NSPoint) -> Bool {
        guard let layoutManager, let container = textContainer, let storage = textStorage else { return false }
        let inContainer = NSPoint(x: point.x - textContainerInset.width, y: point.y - textContainerInset.height)
        let index = layoutManager.characterIndex(
            for: inContainer,
            in: container,
            fractionOfDistanceBetweenInsertionPoints: nil
        )
        guard index < storage.length else { return false }
        return storage.attribute(.link, at: index, effectiveRange: nil) != nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        textStorage?.enumerateAttribute(.link, in: NSRange(location: 0, length: textStorage?.length ?? 0)) { value, range, _ in
            guard value != nil else { return }
            layoutManager?.enumerateEnclosingRects(
                forGlyphRange: range,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: textContainer!
            ) { rect, _ in
                self.addCursorRect(rect, cursor: .pointingHand)
            }
        }
    }
}

private extension Font.Weight {
    var nsWeight: NSFont.Weight {
        switch self {
        case .semibold: return .semibold
        case .bold: return .bold
        case .medium: return .medium
        case .light: return .light
        default: return .regular
        }
    }
}

// MARK: - Code block

struct CodeBlockView: View {
    let language: String?
    let code: String
    let identifier: String
    @ObservedObject var store: AppStore

    private var justCopied: Bool { store.copiedBlockId == identifier }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(language?.uppercased() ?? "CODE")
                    .font(AppFont.chat(9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    store.markCopied(identifier)
                } label: {
                    Text(justCopied ? "Copied" : "Copy")
                        .font(AppFont.chat(9.5))
                        .foregroundStyle(justCopied ? Color.green : Color.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(justCopied ? "Copied" : "Copy code")
                .tip(justCopied ? "Copied" : "Copy to clipboard")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)

            Divider()

            ScrollView(.horizontal, showsIndicators: false) {
                Text(Self.highlighted(code, language: language))
                    .font(AppFont.mono(11.5))
                    .textSelection(.enabled)
                    .padding(8)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    static func highlighted(_ code: String, language: String?) -> AttributedString {
        let text = code as NSString
        var result = AttributedString()
        var cursor = 0

        for span in CodeHighlighter.spans(in: code, language: language).sorted(by: { $0.range.location < $1.range.location }) {
            let start = max(cursor, min(span.range.location, text.length))
            let end = min(start + span.range.length, text.length)
            guard end >= start else { continue }
            if start > cursor {
                result += AttributedString(text.substring(with: NSRange(location: cursor, length: start - cursor)))
            }
            var piece = AttributedString(text.substring(with: NSRange(location: start, length: end - start)))
            piece.foregroundColor = color(for: span.kind)
            result += piece
            cursor = end
        }

        if cursor < text.length {
            result += AttributedString(text.substring(from: cursor))
        }
        return result
    }

    static func color(for kind: HighlightKind) -> Color {
        switch kind {
        case .keyword: return Color(red: 0.79, green: 0.42, blue: 0.83)
        case .string: return Color(red: 0.34, green: 0.65, blue: 0.38)
        case .comment: return Color(nsColor: .tertiaryLabelColor)
        case .number: return Color(red: 0.85, green: 0.55, blue: 0.25)
        }
    }
}

/// Simple grid for GitHub-style tables: header row, zebra-free body, horizontal
/// scroll when the table is wider than the transcript.
struct MarkdownTable: View {
    let header: [String]
    let rows: [[String]]

    var body: some View {
        // Bounded to the pane. Inside a horizontal ScrollView the grid took whatever width
        // its content asked for, so one wide table stretched the transcript and had to be
        // scrolled sideways; cells now share the available width and wrap instead.
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                    Text(MarkdownText.attributed(cell))
                        .font(AppFont.chat(11.5, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05))
                }
            }
            Divider()
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                        Text(MarkdownText.attributed(cell))
                            .font(AppFont.chat(11.5))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if rowIndex < rows.count - 1 {
                    Divider().opacity(0.5)
                }
            }
        }
        .textSelection(.enabled)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
}
