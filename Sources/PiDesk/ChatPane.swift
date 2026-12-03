import SwiftUI
import PiDeskCore

struct ChatPane: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            MessageList(store: store)
            WidgetStack(store: store, placement: .aboveEditor)
            Divider()
            if store.isSlashPaletteVisible {
                SlashPaletteView(store: store)
            }
            Composer(store: store)
            WidgetStack(store: store, placement: .belowEditor)
            if store.showsUsageBar {
                UsageBar(store: store)
            }
            if store.showTerminal {
                Divider()
                TerminalDock(store: store)
                    .frame(height: store.preferences.terminalHeight)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The transcript paints `textBackgroundColor`; everything below it (composer, usage
        // bar) inherits the window colour instead and showed as a grey band in light mode.
        // Same colour here so the input bar reads as part of the conversation pane. The
        // widget stacks and the terminal dock paint their own backgrounds on top.
        .background(Color(nsColor: .textBackgroundColor))
        .overlay {
            if store.isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $store.isDropTargeted) { providers in
            AttachmentDropHandler.handle(providers, store: store)
        }
        // The transcript scrolls under the titlebar (fullSizeContentView). HIG asks to
        // avoid custom toolbar backgrounds and to let the system material do the work, so
        // the strip is the standard bar material rather than a hand-painted colour; it
        // blurs whatever scrolls beneath it and follows light/dark automatically.
        .overlay(alignment: .top) {
            Rectangle()
                .fill(.bar)
                .frame(height: 52)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    store.toggleSidebar()
                } label: {
                    Image(systemName: "sidebar.leading")
                }
                .tip("Show/Hide Sidebar (⌃⌘S)")
                .accessibilityLabel("Show or hide the session sidebar")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.startNewSession()
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .tip("New session (⌘N)")
                .accessibilityLabel("New session")
            }
            ToolbarItem {
                Button {
                    store.showTerminal.toggle()
                } label: {
                    Image(systemName: "terminal")
                        .padding(.horizontal, 4)
                }
                .tip("Toggle terminal (⌘J)")
                .accessibilityLabel("Terminal")
            }
            ToolbarItem {
                Button {
                    store.refreshSessions()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .padding(.horizontal, 4)
                }
                .tip("Reload session list (⌘R)")
                .accessibilityLabel("Reload sessions")
            }
            ToolbarItem {
                Button {
                    store.showPackages = true
                } label: {
                    Image(systemName: "shippingbox")
                        .padding(.horizontal, 4)
                }
                .tip("Packages (⇧⌘P)")
                .accessibilityLabel("Packages")
            }
            ToolbarItem {
                Button {
                    store.showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .padding(.horizontal, 4)
                }
                .tip("Settings (⌘,)")
                .accessibilityLabel("Settings")
            }
        }
    }
}

/// Output from an extension notification: stays in the transcript, unlike the
/// one-line status bar.
struct NoticeRow: View {
    let notice: AppStore.Notice

    private var tint: Color {
        switch notice.level {
        case "error": return .red
        case "warning": return .orange
        default: return .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("pi", systemImage: "info.circle")
                .font(AppFont.ui(9.5))
                .foregroundStyle(tint)
            Text(notice.text)
                .font(AppFont.ui(10.5))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct MessageList: View {
    @ObservedObject var store: AppStore

    private var bottomID: String { "bottom-\(store.scrollAnchorId)" }

    var body: some View {
        // The rows are non-lazy, so `scrollTo` cannot miss them: it is used instead of
        // `scrollPosition`, which kept ignoring the request on a long session.
        ScrollViewReader { proxy in
            scrollContent
                .onAppear { store.settleTranscriptAtBottom() }
                .onChange(of: store.scrollAnchorId) { _, _ in
                    // Applied inside the update, not on the next runloop: the transcript
                    // was otherwise laid out at the previous session's offset for a beat.
                    guard let target = store.scrollTargetID else { return }
                    proxy.scrollTo(target, anchor: .bottom)
                }
        }
    }

    private var streamingAnchor: String { "streaming-row" }
    private var workingAnchor: String { "working-row" }

    private var scrollContent: some View {
        ScrollView {
            // debug probe

            // A plain VStack: a lazy one could not be jumped to the end reliably — the
            // rows had not been built yet, so the view landed on empty space (a white
            // pane) and needed a manual scroll to materialise anything. The list is
            // paged to 60 rows, so building them all is affordable.
            VStack(alignment: .leading, spacing: 14) {
                if store.messages.isEmpty && store.streamingText.isEmpty {
                    Text("Pick a session on the left, or start a new one.")
                        .foregroundStyle(.secondary)
                        .padding(.top, 40)
                }
                if store.hiddenRowCount > 0 {
                    Button {
                        store.loadEarlierRows()
                    } label: {
                        Text("Load \(min(store.hiddenRowCount, AppStore.pageSize)) earlier entries")
                            .font(AppFont.ui(10.5))
                            .padding(.vertical, 3)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .onAppear { store.loadEarlierRows() }
                }
                ForEach(store.visibleRows) { row in
                    switch row {
                    case let .message(message):
                        MessageRow(
                            message: message,
                            store: store,
                            isThinkingExpanded: store.expandedThinking.contains(message.id),
                            onToggleThinking: { store.toggleThinking(message.id) }
                        )
                    case let .workflow(workflow):
                        WorkflowCard(
                            workflow: workflow,
                            store: store,
                            isExpanded: store.expandedWorkflows.contains(workflow.id),
                            expandedCallIds: store.expandedToolCalls,
                            onToggle: { store.toggleWorkflow(workflow.id) },
                            onToggleCall: { store.toggleToolCall($0) },
                            onPreview: { store.preview($0) }
                        )
                    }
                }
                ForEach(store.notices) { notice in
                    NoticeRow(notice: notice)
                        .id(notice.id.uuidString)
                }
                if !store.streamingText.isEmpty {
                    MessageRow(
                        message: ChatMessage(id: "streaming", role: .assistant, text: store.streamingText),
                        store: store,
                        isStreaming: true
                    )
                    .id(streamingAnchor)
                }
                if store.isStreaming {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("pi is working…").font(AppFont.ui(11)).foregroundStyle(.secondary)
                    }
                    .id(workingAnchor)
                }
                Color.clear
                    .frame(height: 1)
                    .id(bottomID)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .overlay(alignment: .topLeading) {
                ThemedScrollArea(
                    background: .textBackgroundColor,
                    knob: NSColor.tertiaryLabelColor,
                    onResolve: { TranscriptProbe.shared.adopt($0) }
                )
                .frame(width: 0, height: 0)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

struct MessageRow: View {
    let message: ChatMessage
    /// Deliberately unobserved. The list above observes the store and hands down the two
    /// pieces of state this row reads, so a streaming delta or a sidebar hover no longer
    /// re-renders every visible row.
    let store: AppStore
    var isThinkingExpanded = false
    var onToggleThinking: () -> Void = {}
    var isStreaming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(label)
                    .font(AppFont.ui(10.5, weight: .semibold))
                    .foregroundStyle(labelColor)
                Spacer()
            }
            if !message.thinking.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ThinkingView(
                    text: message.thinking,
                    isExpanded: isThinkingExpanded,
                    onToggle: onToggleThinking
                )
            }
            if !message.text.isEmpty {
                if message.role == .assistant && !isStreaming {
                    MarkdownText(text: message.text, store: store, ownerId: "msg-\(message.id)")
                } else if message.role == .assistant {
                    // Markdown would be re-parsed for every streamed delta.
                    Text(message.text)
                        .textSelection(.enabled)
                        .font(AppFont.chat(12.5))
                        .lineSpacing(AppFont.chatLineSpacing(12.5))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(message.text)
                        .textSelection(.enabled)
                        .font(AppFont.chat(12.5))
                        .lineSpacing(AppFont.chatLineSpacing(12.5))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var label: String {
        switch message.role {
        case .user: return "YOU"
        case .assistant: return "PI"
        case .toolResult: return message.toolName?.uppercased() ?? "TOOL RESULT"
        case .system: return "SYSTEM"
        case .custom: return "CUSTOM"
        }
    }

    private var labelColor: Color {
        switch message.role {
        case .user: return .accentColor
        case .toolResult: return message.isError ? .red : .secondary
        default: return .secondary
        }
    }
}

struct FailureView: View {
    let message: String
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(AppFont.ui(26))
                .foregroundStyle(.orange)
            Text(message)
                .multilineTextAlignment(.center)
                .font(AppFont.ui(12.5))
                .textSelection(.enabled)
            HStack(spacing: 10) {
                Button("Retry") { store.retryBootstrap() }
                    .buttonStyle(.borderedProminent)
                Button("Settings…") { store.showSettings = true }
                Button("Copy details") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(store.diagnostics, forType: .string)
                }
            }
            Text(store.piBinaryPath.isEmpty ? "pi was not found on PATH" : store.piBinaryPath)
                .font(AppFont.mono(10.5))
                .foregroundStyle(.tertiary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Extension-pinned text blocks (`setWidget`), collapsed past a few lines so a
/// chatty extension cannot push the composer off screen.
struct WidgetStack: View {
    @ObservedObject var store: AppStore
    let placement: ExtensionWidget.Placement

    private static let visibleLineLimit = 6

    private var entries: [ExtensionWidget] {
        store.widgets.filter { $0.placement == placement }
    }

    var body: some View {
        if !entries.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(entries) { widget in
                    WidgetBlock(widget: widget, limit: Self.visibleLineLimit)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .underPageBackgroundColor))
            .overlay(alignment: placement == .aboveEditor ? .top : .bottom) {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 1)
            }
        }
    }
}

struct WidgetBlock: View {
    let widget: ExtensionWidget
    let limit: Int
    @StateObject private var expander = WidgetExpansion()

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(displayedLines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(AppFont.terminalMono(10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if widget.lines.count > limit {
                Button(expander.expanded ? "Show less" : "Show \(widget.lines.count - limit) more lines") {
                    expander.expanded.toggle()
                }
                .buttonStyle(.plain)
                .font(AppFont.ui(9.5))
                .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Extension widget \(widget.key)")
    }

    private var displayedLines: [String] {
        expander.expanded ? widget.lines : Array(widget.lines.prefix(limit))
    }
}

struct AttachmentChips: View {
    @ObservedObject var store: AppStore

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(store.pendingImages) { image in
                    chip(name: image.name, detail: "\(image.byteCount / 1024) KB", id: image.id, preview: image.previewData)
                }
                ForEach(store.pendingFiles) { file in
                    chip(name: file.name, detail: nil, id: file.id, preview: nil)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
    }

    private func chip(name: String, detail: String?, id: String, preview: Data?) -> some View {
        HStack(spacing: 5) {
            if let preview, let image = NSImage(data: preview) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Image(systemName: "doc.text")
                    .font(AppFont.ui(10))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(AppFont.ui(10.5))
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(AppFont.ui(9))
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                store.removeAttachment(id: id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(AppFont.ui(10))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(name)")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.08)))
    }
}
