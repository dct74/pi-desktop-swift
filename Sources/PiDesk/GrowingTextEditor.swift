import AppKit
import SwiftUI
import PiDeskCore

/// Multi-line composer backed by `NSTextView`.
///
/// SwiftUI's `TextField(axis: .vertical)` sizes itself from the *committed* text, so while
/// an IME candidate is still pending the field stays one line tall and the marked text is
/// clipped to a sliver. An `NSTextView` lays the marked text out like any other text, so the
/// height taken from its layout manager is right during composition too.
struct GrowingTextEditor: NSViewRepresentable {
    @Binding var text: String
    /// Return submits; Shift-Return inserts a newline.
    let onSubmit: () -> Void
    /// The height the editor needs right now, so the caller can size the view. SwiftUI only
    /// re-asks `sizeThatFits` when its inputs change, and an IME candidate changes neither
    /// the binding nor any other input — so the editor reports the height itself.
    let onHeightChange: (CGFloat) -> Void
    /// Whether the field holds anything, marked (pending IME) text included.
    let onContentChange: (Bool) -> Void
    var minLines: Int = 1
    var maxLines: Int = 8
    var fontSize: CGFloat = 12.5

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = EditorTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 0, height: 1)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.font = AppFont.nsChatFont(size: fontSize)
        textView.onSubmit = onSubmit
        textView.onHeightChange = onHeightChange
        textView.onContentChange = onContentChange
        textView.string = text
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.typingAttributes = [.font: AppFont.nsChatFont(size: fontSize), .foregroundColor: NSColor.labelColor]

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        scroll.borderType = .noBorder
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? EditorTextView else { return }
        textView.onSubmit = onSubmit
        textView.onHeightChange = onHeightChange
        textView.onContentChange = onContentChange
        textView.font = AppFont.nsChatFont(size: fontSize)
        // Never write into the field while an IME composition is in progress: the marked
        // text lives in the text storage, so `string` differs from the binding and
        // overwriting it dropped the first character of the next line (the "f" of "fa").
        guard !textView.hasMarkedText(), textView.string != text else { return }
        let selected = textView.selectedRange()
        textView.string = text
        textView.setSelectedRange(NSRange(location: min(selected.location, (text as NSString).length), length: 0))
        // The store wrote the binding (slash completion, session restore) and no delegate call
        // follows. Deferred: writing store state inside a SwiftUI update pass is what kept the
        // window's layout dirty in 0.9.16.
        DispatchQueue.main.async { [weak textView] in textView?.reportContent() }
    }

}

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: GrowingTextEditor

        init(_ parent: GrowingTextEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? EditorTextView else { return }
            // While a candidate is pending the string still holds the marked text; pushing it
            // into the binding would leave half a character there if the user cancels.
            if !textView.hasMarkedText(), parent.text != textView.string {
                parent.text = textView.string
            }
            // The marked text changes the height without changing the committed string.
            textView.reportHeight()
        }
    }

    final class EditorTextView: NSTextView {
        var onSubmit: (() -> Void)?
        var onHeightChange: ((CGFloat) -> Void)?
        var onContentChange: ((Bool) -> Void)?
        private var lastHasContent = false
        private var lastWidth: CGFloat = 0
        private var minLines = 1
        private var maxLines = 8

        private var lastReported: CGFloat = 0

        func reportHeight(width: CGFloat? = nil, minLines: Int? = nil, maxLines: Int? = nil) {
            if let width, width > 0 {
                guard abs(width - lastWidth) > 0.5 else { return }
                lastWidth = width
            }
            if let minLines { self.minLines = minLines }
            if let maxLines { self.maxLines = maxLines }
            guard lastWidth > 0 else { return }
            let height = fittingHeight(for: lastWidth, minLines: self.minLines, maxLines: self.maxLines)
            // Only a real change may reach the store: reporting on every layout pass is what
            // kept the window's layout dirty for 300 iterations.
            guard abs(height - lastReported) > 0.5 else { return }
            lastReported = height
            onHeightChange?(height)
        }

        /// Content means committed text or a candidate still pending: the placeholder must be
        /// gone either way. Only a real change reaches the store, and never from `layout()`.
        func reportContent() {
            let has = !string.isEmpty || hasMarkedText()
            guard has != lastHasContent else { return }
            lastHasContent = has
            onContentChange?(has)
        }

        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            // The candidate line is laid out but is not part of `string` yet.
            DispatchQueue.main.async { [weak self] in
                self?.reportHeight()
                self?.reportContent()
            }
        }

        override func unmarkText() {
            super.unmarkText()
            DispatchQueue.main.async { [weak self] in
                self?.reportHeight()
                self?.reportContent()
            }
        }

        override func didChangeText() {
            super.didChangeText()
            reportHeight()
            reportContent()
        }

        override func layout() {
            super.layout()
            if bounds.width > 0, abs(bounds.width - lastWidth) > 0.5 { reportHeight(width: bounds.width) }
        }

        /// Height for the current content, counted from the layout manager so a pending IME
        /// candidate (marked text) is included.
        func fittingHeight(for width: CGFloat, minLines: Int, maxLines: Int) -> CGFloat {
            guard let container = textContainer, let layout = layoutManager else { return 20 }
            container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container).height
            let lineHeight = (layout.defaultLineHeight(for: font ?? .systemFont(ofSize: 12))) + textContainerInset.height * 2
            let minimum = lineHeight * CGFloat(minLines) + textContainerInset.height * 2
            let maximum = lineHeight * CGFloat(maxLines) + textContainerInset.height * 2
            return min(max(used + textContainerInset.height * 2 + 2, minimum), maximum)
        }

        override func doCommand(by selector: Selector) {
            // Return submits; Shift-Return keeps the newline behaviour.
            if selector == #selector(NSResponder.insertNewline(_:)),
               !NSEvent.modifierFlags.contains(.shift) {
                onSubmit?()
                return
            }
            super.doCommand(by: selector)
        }

        override func becomeFirstResponder() -> Bool {
            let result = super.becomeFirstResponder()
            if result { NSTextInputContext.current?.invalidateCharacterCoordinates() }
            return result
        }
    }

