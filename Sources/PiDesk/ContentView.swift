import SwiftUI
import PiDeskCore

struct ContentView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        NavigationSplitView {
            SessionSidebar(store: store)
                .navigationSplitViewColumnWidth(
                    min: AppPreferences.sidebarWidthRange.lowerBound,
                    ideal: store.preferences.sidebarWidth,
                    max: AppPreferences.sidebarWidthRange.upperBound
                )
        } detail: {
            switch store.phase {
            case let .failed(message):
                FailureView(message: message, store: store)
            default:
                ChatPane(store: store)
            }
        }
        .frame(minWidth: 820, minHeight: 520)
        .preferredColorScheme(colorScheme)
        .sheet(isPresented: $store.showSettings) {
            SettingsSheet(store: store, isPresented: $store.showSettings)
        }
        .sheet(isPresented: $store.showPackages) {
            PackagesSheet(store: store, isPresented: $store.showPackages)
        }
        .sheet(isPresented: $store.showTreeSheet) {
            SessionTreeSheet(store: store, isPresented: $store.showTreeSheet)
        }
        .sheet(isPresented: $store.showForkSheet) {
            ForkSheet(store: store, isPresented: $store.showForkSheet)
        }
        .sheet(item: $store.extensionDialog) { dialog in
            ExtensionDialogSheet(store: store, dialog: dialog)
        }
        .sheet(item: $store.previewFile) { preview in
            FilePreviewSheet(preview: preview, isPresented: Binding(
                get: { store.previewFile != nil },
                set: { if !$0 { store.previewFile = nil } }
            ))
        }
        .onChange(of: store.windowTitle) { _, title in
            NSApp.windows.first?.title = title
        }
    }

    private var colorScheme: ColorScheme? {
        switch store.preferences.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

private struct SessionSidebar: View {
    @ObservedObject var store: AppStore

    private var grouped: [(project: String, sessions: [SessionSummary])] {
        let grouped = Dictionary(grouping: store.sessions) { $0.projectName }
        return grouped
            // Ties on `modified` are common (several sessions written in the same
            // second). Without a tiebreaker the order changes between renders, so the
            // row under the pointer and the row that ends up highlighted disagree.
            .map {
                (project: $0.key, sessions: $0.value.sorted {
                    $0.modified == $1.modified ? $0.path.path < $1.path.path : $0.modified > $1.modified
                })
            }
            .sorted { $0.project == $1.project ? false : $0.project < $1.project }
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.sessions.isEmpty {
                ContentUnavailableView("No sessions yet", systemImage: "tray", description: Text("Sessions from the terminal CLI appear here."))
            } else {
                List {
                    ForEach(grouped, id: \.project) { group in
                        Section(group.project) {
                            ForEach(group.sessions) { session in
                                SessionRow(session: session, store: store)
                                    .contextMenu {
                                        SessionContextMenu(store: store, session: session)
                                    }
                                    .listRowInsets(EdgeInsets())
                                    // The row background covers the full row width, insets
                                    // included, so the tint reaches the divider.
                                    .listRowBackground(SessionRowBackground(
                                        isSelected: store.selectedSessionPath == session.path,
                                        isHovering: store.hoveredSessionPath == session.path
                                    ))
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        store.selectedSessionPath = session.path
                                        Task { await store.open(session: session) }
                                    }
                                    .onHover { inside in
                                        if inside {
                                            store.hoveredSessionPath = session.path
                                        } else if store.hoveredSessionPath == session.path {
                                            store.hoveredSessionPath = nil
                                        }
                                    }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
    }
}

/// Painted by the List as the row background: spans the whole row, insets included.
private struct SessionRowBackground: View {
    let isSelected: Bool
    let isHovering: Bool

    var body: some View {
        Rectangle()
            .fill(isSelected
                ? Color.accentColor.opacity(0.20)
                : (isHovering ? Color.primary.opacity(0.08) : Color.clear))
    }
}

private struct SessionRow: View {
    let session: SessionSummary
    @ObservedObject var store: AppStore

    private var isSelected: Bool { store.selectedSessionPath == session.path }
    private var isHovering: Bool { store.hoveredSessionPath == session.path }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(session.title)
                .lineLimit(1)
                .font(AppFont.ui(12.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.accentColor : .primary)
            Text(session.modified, format: .relative(presentation: .named))
                .font(AppFont.ui(10.5))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .background(alignment: .topLeading) {
            // Zero-size probe: its superview chain leads to the List's NSScrollView, so
            // the sidebar keeps the themed scroller (the track is painted in the window
            // background instead of the system's translucent strip).
            ThemedScrollArea(background: .windowBackgroundColor, knob: NSColor.tertiaryLabelColor)
                .frame(width: 0, height: 0)
        }
    }
}

private struct ChatPane: View {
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
        // The transcript scrolls under the titlebar (fullSizeContentView), so an
        // opaque strip in the conversation's own background keeps the toolbar legible
        // without turning it into a separate grey bar.
        .overlay(alignment: .top) {
            Color(nsColor: .textBackgroundColor)
                .frame(height: 52)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
        }
        .toolbar {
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
private struct NoticeRow: View {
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

private struct MessageList: View {
    @ObservedObject var store: AppStore

    private var bottomID: String { "bottom-\(store.scrollAnchorId)" }

    var body: some View {
        // The rows are non-lazy, so `scrollTo` cannot miss them: it is used instead of
        // `scrollPosition`, which kept ignoring the request on a long session.
        ScrollViewReader { proxy in
            scrollContent
                .onAppear { store.settleTranscriptAtBottom() }
                .onChange(of: store.scrollAnchorId) { _, _ in
                    guard let target = store.scrollTargetID else { return }
                    DispatchQueue.main.async {
                        proxy.scrollTo(target, anchor: .bottom)
                    }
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
                        MessageRow(message: message, store: store)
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

private struct MessageRow: View {
    let message: ChatMessage
    @ObservedObject var store: AppStore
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
                    isExpanded: store.expandedThinking.contains(message.id),
                    onToggle: { store.toggleThinking(message.id) }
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

private struct SlashPaletteView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(store.slashEntries.enumerated()), id: \.element.id) { index, entry in
                            SlashRow(entry: entry, selected: index == store.slashSelection) {
                                store.runSlash(entry)
                            }
                        }
                    }
                }
                .onChange(of: store.slashSelection) { _, selection in
                    let entries = store.slashEntries
                    guard entries.indices.contains(selection) else { return }
                    withAnimation(.easeOut(duration: 0.1)) {
                        proxy.scrollTo(entries[selection].id, anchor: .center)
                    }
                }
            }
            .frame(maxHeight: 240)

            HStack(spacing: 6) {
                Text("↑↓ select · ⏎ run · esc dismiss")
                    .font(AppFont.ui(9.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text("\(store.slashEntries.count)")
                    .font(AppFont.ui(9.5))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .top) { Divider() }
    }
}

private struct SlashRow: View {
    let entry: AppStore.SlashEntry
    let selected: Bool
    let run: () -> Void

    var body: some View {
        Button(action: run) {
            HStack(spacing: 8) {
                Text(entry.title)
                    .font(AppFont.ui(12, weight: .medium))
                    .lineLimit(1)
                if !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(AppFont.ui(10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if !entry.badge.isEmpty {
                    Text(entry.badge)
                        .font(AppFont.ui(9))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.18) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(entry.id)
    }
}

/// Token, cache, context and spend figures — the Pi Desk equivalent of the TUI
/// footer's stats line.
private struct UsageBar: View {
    @ObservedObject var store: AppStore

    private var left: String {
        var parts: [String] = []
        if let stats = store.stats {
            // Same as the TUI footer: zero counters are left out.
            if stats.input > 0 { parts.append("↑\(AppStore.formatTokens(stats.input))") }
            if stats.output > 0 { parts.append("↓\(AppStore.formatTokens(stats.output))") }
        }
        if let cache = store.cacheHitText { parts.append(cache) }
        if let context = store.contextText { parts.append(context) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(left)
                .foregroundStyle(contextColor)

            Spacer(minLength: 8)
            if let cost = store.sessionCostText {
                Text(cost)
                    .foregroundStyle(.orange)
            }
            if let balance = store.balance {
                Text("|")
                    .foregroundStyle(.tertiary)
                Text(DeepSeekAccount.format(balance))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .font(AppFont.ui(10.5))
        .lineLimit(1)
        // 18pt, not the composer's 12pt: the model row's HStack adds its own inset for
        // the borderless menu, and lining the first glyph up with the cpu icon needs
        // the extra 6pt.
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .tip(store.usageTooltip)
    }

    private var contextColor: Color {
        switch store.contextPercentValue ?? 0 {
        case 90...: return .red
        case 70...: return .orange
        default: return .secondary
        }
    }
}

private struct Composer: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    TextField("Message pi…", text: $store.composerText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(AppFont.ui(12.5))
                        .lineLimit(1...8)
                        .onSubmit {
                            if !store.acceptSlashSelection() { store.send() }
                        }
                    if store.isStreaming {
                        Button {
                            store.sendAsSteer.toggle()
                        } label: {
                            Label(
                                store.sendAsSteer ? "steer: delivered after current tool calls" : "follow-up: delivered when the run ends",
                                systemImage: store.sendAsSteer ? "arrow.turn.down.right" : "tray.and.arrow.down"
                            )
                            .font(AppFont.ui(9.5))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }

            HStack(spacing: 8) {
                Button {
                    store.pickAttachments()
                } label: {
                    Image(systemName: "paperclip")
                }
                .buttonStyle(.borderless)
                .tip("Attach files")

                if store.isStreaming {
                    Button("Stop") { store.abort() }
                        .buttonStyle(.bordered)
                    Button(store.sendAsSteer ? "Steer" : "Queue") { store.send() }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button("Send") { store.send() }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            }
            .padding(10)

            if !store.pendingImages.isEmpty || !store.pendingFiles.isEmpty {
                AttachmentChips(store: store)
            }

            HStack(spacing: 10) {
                ModelMenu(store: store)
                if !store.thinkingLevels.isEmpty {
                    ThinkingMenu(store: store)
                }
                SessionMenu(store: store)
                if store.queue.total > 0 {
                    Button {
                        store.clearQueue()
                    } label: {
                        Label("\(store.queue.total) queued · clear", systemImage: "xmark.circle")
                            .font(AppFont.ui(10.5))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
                    .tip("Clear queued messages")
                }
                Spacer()
                if !store.statusLine().isEmpty {
                    Text(store.statusLine())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .font(AppFont.ui(10.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
}

private struct FailureView: View {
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

// MARK: - M3 menus

private struct ModelMenu: View {
    @ObservedObject var store: AppStore

    var body: some View {
        Menu {
            ForEach(store.modelsByProvider, id: \.provider) { group in
                Section(group.provider) {
                    ForEach(group.models) { model in
                        Button {
                            store.selectModel(model)
                        } label: {
                            if model.provider == store.currentProvider, model.id == store.currentModelId {
                                Label(model.name, systemImage: "checkmark")
                            } else {
                                Text(model.name)
                            }
                        }
                    }
                }
            }
            if store.models.isEmpty {
                Text("No models reported")
            }
        } label: {
            Label(
                store.currentModelId.isEmpty ? "Model" : store.currentModelId,
                systemImage: "cpu"
            )
            .font(AppFont.ui(10.5))

        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .tip("Model — current: \(store.currentModelId.isEmpty ? "unknown" : store.currentModelId)")
    }
}

private struct ThinkingMenu: View {
    @ObservedObject var store: AppStore

    var body: some View {
        Menu {
            ForEach(store.thinkingLevels, id: \.self) { level in
                Button {
                    store.selectThinkingLevel(level)
                } label: {
                    if level == store.currentThinking {
                        Label(level, systemImage: "checkmark")
                    } else {
                        Text(level)
                    }
                }
            }
        } label: {
            Label(store.currentThinking.isEmpty ? "thinking" : store.currentThinking, systemImage: "brain")
                .font(AppFont.ui(10.5))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .tip("Thinking level — compact, compress, clone, fork, session tree")
    }
}

private struct SessionMenu: View {
    @ObservedObject var store: AppStore

    var body: some View {
        Menu {
            Button("Compact context…") { store.compactContext() }
            Button(store.autoCompaction ? "Auto-compaction: on" : "Auto-compaction: off") {
                store.toggleAutoCompaction()
            }
            Divider()
            Button("Clone session") {
                store.cloneCurrentSession()
            }
            Button("Fork from message…") {
                store.loadForkOptions()
                store.showForkSheet = true
            }
            Divider()
            Button("Session tree…") {
                store.loadSessionTree()
                store.showTreeSheet = true
            }
        } label: {
            Label("Session", systemImage: "slider.horizontal.3")
                .font(AppFont.ui(10.5))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

private struct SessionTreeSheet: View {
    @ObservedObject var store: AppStore
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Session tree").font(AppFont.ui(13, weight: .semibold))
                Spacer()
                Button("Reload") { store.loadSessionTree() }
                Button("Done") { isPresented = false }
            }
            .padding(12)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if store.treeRows.isEmpty {
                        Text("No entries yet.").foregroundStyle(.secondary).padding(12)
                    }
                    ForEach(store.treeRows) { row in
                        HStack(spacing: 6) {
                            // Linear sessions chain thousands of entries deep; keep the
                            // indentation readable and print the real depth instead.
                            Text(String(repeating: "  ", count: min(row.depth, 12)))
                            if row.depth > 12 {
                                Text("#\(row.depth)")
                                    .font(AppFont.mono(9))
                                    .foregroundStyle(.tertiary)
                            }
                            Text(row.isLeaf ? "●" : "○")
                                .foregroundStyle(row.isLeaf ? Color.accentColor : .secondary)
                                .font(AppFont.ui(8))
                            Text(row.label)
                                .font(AppFont.mono(11))
                                .foregroundStyle(row.isLeaf ? .primary : .secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 2)
                    }
                }
                .padding(.vertical, 8)
            }
        }
        .frame(width: 620, height: 460)
    }
}

private struct ForkSheet: View {
    @ObservedObject var store: AppStore
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Fork from a message").font(AppFont.ui(13, weight: .semibold))
                Spacer()
                Button("Cancel") { isPresented = false }
            }
            .padding(12)
            Divider()
            if store.forkOptions.isEmpty {
                Text("No user messages to fork from yet.")
                    .foregroundStyle(.secondary)
                    .padding(16)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(store.forkOptions) { option in
                            Button {
                                isPresented = false
                                store.fork(from: option)
                            } label: {
                                Text(option.text)
                                    .font(AppFont.ui(11.5))
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
            }
        }
        .frame(width: 620, height: 420)
    }
}

// MARK: - M5 sheets

struct ExtensionDialogSheet: View {
    @ObservedObject var store: AppStore
    let dialog: ExtensionDialog

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(dialog.title.isEmpty ? "Extension" : dialog.title)
                .font(AppFont.ui(13, weight: .semibold))
            if let message = dialog.message, !message.isEmpty {
                Text(message)
                    .font(AppFont.ui(12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            switch dialog.kind {
            case let .select(options):
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(options, id: \.self) { option in
                        Button(option) {
                            store.answerExtensionDialog(value: option, confirmed: nil)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            case .confirm:
                HStack(spacing: 10) {
                    Button("Cancel") { store.answerExtensionDialog(value: nil, confirmed: false) }
                    Button("OK") { store.answerExtensionDialog(value: nil, confirmed: true) }
                        .buttonStyle(.borderedProminent)
                }
            case let .input(placeholder, _):
                TextField(placeholder ?? "", text: $store.extensionDialogDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { store.answerExtensionDialog(value: store.extensionDialogDraft, confirmed: nil) }
                dialogActions(value: store.extensionDialogDraft)
            case .editor:
                TextEditor(text: $store.extensionDialogDraft)
                    .font(AppFont.mono(11.5))
                    .frame(minHeight: 180)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
                dialogActions(value: store.extensionDialogDraft)
            }

            if let timeout = dialog.timeoutMs, timeout > 0 {
                Text("auto-cancels in \(timeout / 1000)s")
                    .font(AppFont.ui(10))
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(width: 460, height: dialog.kind == .editorKind ? 420 : nil)
    }

    private func dialogActions(value: String) -> some View {
        HStack(spacing: 10) {
            Button("Cancel") { store.answerExtensionDialog(value: nil, confirmed: nil) }
            Button("Submit") { store.answerExtensionDialog(value: value, confirmed: nil) }
                .buttonStyle(.borderedProminent)
        }
    }
}

private extension ExtensionDialog.Kind {
    static var editorKind: ExtensionDialog.Kind { .editor(prefill: nil) }
}

struct FilePreviewSheet: View {
    let preview: FilePreview
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(preview.path)
                    .font(AppFont.mono(11))
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                Button("Done") { isPresented = false }
            }
            .padding(12)
            Divider()
            if let error = preview.error {
                Text(error)
                    .foregroundStyle(.secondary)
                    .padding(16)
            } else if preview.isBinary {
                Text("Binary file — no preview.")
                    .foregroundStyle(.secondary)
                    .padding(16)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    Text(preview.text)
                        .font(AppFont.mono(11))
                        .textSelection(.enabled)
                        .padding(12)
                }
                if preview.truncated {
                    Divider()
                    Text("Truncated at \(FilePreview.byteLimit / 1024) KB")
                        .font(AppFont.ui(10))
                        .foregroundStyle(.secondary)
                        .padding(8)
                }
            }
        }
        .frame(width: 780, height: 560)
    }
}

/// Right-click menu for a session row.
struct SessionContextMenu: View {
    @ObservedObject var store: AppStore
    let session: SessionSummary

    var body: some View {
        Button("Open") {
            store.selectedSessionPath = session.path
            Task { await store.open(session: session) }
        }
        Button("Rename…") {
            store.rename(session)
        }
        Button("Fork from message…") {
            store.forkFromSession(session)
        }
        Divider()
        Button("Copy session path") {
            store.copyToPasteboard(session.path.path)
        }
        Button("Copy session ID") {
            store.copyToPasteboard(session.id)
        }
        Button("Reveal in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([session.path])
        }
        Button("Open project folder") {
            NSWorkspace.shared.open(URL(fileURLWithPath: session.cwd))
        }
        Divider()
        Button("Reload list") {
            store.refreshSessions()
        }
        Divider()
        Button("Delete session…") {
            store.confirmDelete(session)
        }
    }
}

// MARK: - Attachments

/// Loads dropped file URLs from the drop providers.
enum AttachmentDropHandler {
    static func handle(_ providers: [NSItemProvider], store: AppStore) -> Bool {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()

        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                defer { group.leave() }
                guard let url else { return }
                lock.lock()
                urls.append(url)
                lock.unlock()
            }
        }

        guard providers.contains(where: { $0.canLoadObject(ofClass: URL.self) }) else { return false }

        group.notify(queue: .main) {
            let ordered = urls.sorted { $0.path < $1.path }
            MainActor.assumeIsolated {
                store.addAttachments(urls: ordered)
            }
        }
        return true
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

// MARK: - Extension widgets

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

private struct WidgetBlock: View {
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

/// Per-widget expansion state (no @State available with the CLT toolchain).
final class WidgetExpansion: ObservableObject {
    @Published var expanded = false
}
