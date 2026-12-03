import SwiftUI
import PiDeskCore

struct SessionSidebar: View {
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

    /// Rows of the pinned queue section: finished work leaves once it was opened.
    private var queue: [OffpeakTask] {
        store.visibleOffpeakTasks
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.sessions.isEmpty && queue.isEmpty {
                ContentUnavailableView("No sessions yet", systemImage: "tray", description: Text("Sessions from the terminal CLI appear here."))
            } else {
                List {
                    // Pinned above the projects: a queued task is work in flight, not a
                    // project to browse. The count is in the header so a collapsed-looking
                    // section never hides queued work.
                    if !queue.isEmpty {
                        Section("Scheduled \(queue.count)") {
                            ForEach(queue) { task in
                                OffpeakTaskRow(task: task)
                                    .listRowInsets(EdgeInsets())
                                    .listRowBackground(SessionRowBackground(
                                        isSelected: store.selectedOffpeakTaskId == task.id,
                                        isHovering: store.hoveredOffpeakTaskId == task.id
                                    ))
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        store.openOffpeakTask(task)
                                    }
                                    .pointerCursor()
                                    .onHover { inside in
                                        if inside {
                                            store.hoveredOffpeakTaskId = task.id
                                        } else if store.hoveredOffpeakTaskId == task.id {
                                            store.hoveredOffpeakTaskId = nil
                                        }
                                    }
                            }
                        }
                    }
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
                                        store.selectedOffpeakTaskId = nil
                                        store.selectedSessionPath = session.path
                                        Task { await store.open(session: session) }
                                    }
                                    .pointerCursor()
                                    // A List row's screen rect does not come through
                                    // reliably (the tip landed far from the row), and the
                                    // warning is already carried by the dimmed title.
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
        // While the sidebar is on screen its toggle sits here, at the edge next to the
        // divider, like the button in Notes does in the sidebar's own header. When the
        // sidebar is hidden the split view's own toolbar item takes over next to the
        // traffic lights (see `adoptSystemSidebarToggle`), so exactly one toggle is ever
        // visible.
        .overlay(alignment: .topTrailing) {
            if store.columnVisibility != .detailOnly {
                SidebarToggleInSidebar(store: store)
                    .padding(.top, 6)
                    .padding(.trailing, 6)
            }
        }
    }
}

/// The sidebar's own toggle, drawn at the edge beside the divider while the sidebar is on
/// screen (the toolbar item only appears once the sidebar is hidden).
private struct SidebarToggleInSidebar: View {
    @ObservedObject var store: AppStore

    var body: some View {
        Button(action: { store.toggleSidebar() }) {
            Image(systemName: "sidebar.leading")
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .pointerCursor()
        .accessibilityLabel("Hide the session sidebar (⌃⌘S)")
    }
}

/// One row of the pinned queue section: the instruction's own first line, how far it got,
/// and when it last moved.
struct OffpeakTaskRow: View {
    let task: OffpeakTask

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                OffpeakStateBadge(state: task.state)
                Text(task.title)
                    .lineLimit(1)
                    .font(AppFont.ui(12.5, weight: .medium))
            }
            Text(task.updated, format: .relative(presentation: .named))
                .font(AppFont.ui(10.5))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .background(alignment: .topLeading) {
            // Same zero-size probe as a session row: the queue section has to keep the
            // themed scroller even when it is the only section on screen.
            ThemedScrollArea(background: .windowBackgroundColor, knob: NSColor.tertiaryLabelColor)
                .frame(width: 0, height: 0)
        }
    }
}

/// Queued / Running / Done — the queue's own vocabulary, in the app's language.
struct OffpeakStateBadge: View {
    let state: OffpeakTask.State

    var body: some View {
        Text(label)
            .font(AppFont.ui(9.5, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(tint.opacity(0.15), in: Capsule())
    }

    private var label: String {
        switch state {
        case .pending: return "Queued"
        case .running: return "Running"
        case .done: return "Done"
        }
    }

    private var tint: Color {
        switch state {
        case .pending: return .secondary
        case .running: return .accentColor
        case .done: return .green
        }
    }
}

/// Painted by the List as the row background: spans the whole row, insets included.
/// The selection paints the row (a navigation list highlights the selected row
/// persistently), the hover is a static, much lighter tint — no motion, which HIG asks to
/// avoid for interactions that happen this often.
struct SessionRowBackground: View {
    let isSelected: Bool
    let isHovering: Bool

    var body: some View {
        Rectangle()
            .fill(isSelected
                ? Color.accentColor.opacity(0.20)
                : (isHovering ? Color.primary.opacity(0.05) : Color.clear))
    }
}

struct SessionRow: View {
    let session: SessionSummary
    @ObservedObject var store: AppStore

    private var isSelected: Bool { store.selectedSessionPath == session.path }
    private var isHovering: Bool { store.hoveredSessionPath == session.path }

    /// A session whose working directory was deleted (temporary queue runs, removed
    /// projects) cannot be opened — `pi` refuses to switch to it.
    private var titleColor: Color {
        if isSelected { return .accentColor }
        return session.cwdExists ? .primary : .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(session.title)
                .lineLimit(1)
                .font(AppFont.ui(12.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(titleColor)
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

struct SessionTreeSheet: View {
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

struct ForkSheet: View {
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
