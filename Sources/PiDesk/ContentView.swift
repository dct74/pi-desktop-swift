import SwiftUI
import PiDeskCore

struct ContentView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        NavigationSplitView {
            SessionSidebar(store: store)
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 420)
        } detail: {
            switch store.phase {
            case let .failed(message):
                FailureView(message: message)
            default:
                ChatPane(store: store)
            }
        }
        .frame(minWidth: 820, minHeight: 520)
    }
}

private struct SessionSidebar: View {
    @ObservedObject var store: AppStore

    private var grouped: [(project: String, sessions: [SessionSummary])] {
        let grouped = Dictionary(grouping: store.sessions) { $0.projectName }
        return grouped
            .map { (project: $0.key, sessions: $0.value.sorted { $0.modified > $1.modified }) }
            .sorted { $0.project < $1.project }
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.sessions.isEmpty {
                ContentUnavailableView("No sessions yet", systemImage: "tray", description: Text("Sessions from the terminal CLI appear here."))
            } else {
                List(selection: $store.selectedSessionPath) {
                    ForEach(grouped, id: \.project) { group in
                        Section(group.project) {
                            ForEach(group.sessions) { session in
                                SessionRow(session: session)
                                    .tag(Optional(session.path))
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        store.selectedSessionPath = session.path
                                        Task { await store.open(session: session) }
                                    }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.startNewSession()
                } label: {
                    Label("New session", systemImage: "square.and.pencil")
                }
            }
            ToolbarItem {
                Button {
                    store.refreshSessions()
                } label: {
                    Label("Reload sessions", systemImage: "arrow.clockwise")
                }
            }
        }
    }
}

private struct SessionRow: View {
    let session: SessionSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(session.title)
                .lineLimit(1)
                .font(.system(size: 12.5, weight: .medium))
            Text(session.modified, format: .relative(presentation: .named))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct ChatPane: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            MessageList(store: store)
            Divider()
            Composer(store: store)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

private struct MessageList: View {
    @ObservedObject var store: AppStore

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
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
                            .font(.system(size: 10.5))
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
                            isExpanded: store.expandedWorkflows.contains(workflow.id),
                            expandedCallIds: store.expandedToolCalls,
                            onToggle: { store.toggleWorkflow(workflow.id) },
                            onToggleCall: { store.toggleToolCall($0) }
                        )
                    }
                }
                if !store.streamingText.isEmpty {
                    MessageRow(
                        message: ChatMessage(id: "streaming", role: .assistant, text: store.streamingText),
                        store: store
                    )
                }
                if store.isStreaming {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("pi is working…").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
    }
}

private struct MessageRow: View {
    let message: ChatMessage
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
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
                if message.role == .assistant {
                    MarkdownText(text: message.text)
                } else {
                    Text(message.text)
                        .textSelection(.enabled)
                        .font(.system(size: 12.5))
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

private struct Composer: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 8) {
                // A TextField (not TextEditor) keeps the window's accessibility
                // tree intact inside a hand-built NSWindow.
                TextField("Message pi…", text: $store.composerText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .lineLimit(1...8)
                    .onSubmit { store.send() }

                if store.isStreaming {
                    Button("Stop") { store.abort() }
                        .buttonStyle(.bordered)
                } else {
                    Button("Send") { store.send() }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(10)

            HStack(spacing: 8) {
                Text(store.modelLabel)
                if !store.status.isEmpty {
                    Text("·")
                    Text(store.status).lineLimit(1)
                }
                Spacer()
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
}

private struct FailureView: View {
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 26))
                .foregroundStyle(.orange)
            Text(message)
                .multilineTextAlignment(.center)
                .font(.system(size: 12.5))
                .textSelection(.enabled)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
