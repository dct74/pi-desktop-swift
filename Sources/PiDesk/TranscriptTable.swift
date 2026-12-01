import AppKit
import SwiftUI
import PiDeskCore

/// One row of the transcript, flattened so a view-based table can reuse rows.
enum TranscriptItem {
    case emptyState
    case loadEarlier(hidden: Int)
    case message(ChatMessage)
    case workflow(ToolWorkflow)
    case notice(AppStore.Notice)
    case streaming(String)
    case working

    var id: String {
        switch self {
        case .emptyState: return "empty"
        case .loadEarlier: return "load-earlier"
        case let .message(message): return "m-\(message.id)"
        case let .workflow(workflow): return "w-\(workflow.id)"
        case let .notice(notice): return "n-\(notice.id.uuidString)"
        case .streaming: return "streaming"
        case .working: return "working"
        }
    }

    /// Cheap change detector: ids can stay the same while the content grows (streaming,
    /// an expanded card), and only those rows need redrawing.
    var signature: String {
        switch self {
        case .emptyState, .working: return id
        case let .loadEarlier(hidden): return "\(id)-\(hidden)"
        case let .message(message):
            return "\(id)-\(message.text.count)-\(message.thinking.count)-\(message.role.rawValue)"
        case let .workflow(workflow): return "\(id)-\(workflow.calls.count)"
        case let .notice(notice): return "\(id)-\(notice.text.count)"
        case let .streaming(text): return "\(id)-\(text.count)"
        }
    }
}

/// The transcript as an `NSTableView`: rows are recycled, so a long session only lays out
/// what is on screen. The SwiftUI version built every row of the page on every pass, which
/// stayed sticky even after the page was halved.
struct TranscriptTable: NSViewRepresentable {
    @ObservedObject var store: AppStore

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.headerView = nil
        table.backgroundColor = .textBackgroundColor
        table.gridStyleMask = []
        table.intercellSpacing = NSSize(width: 0, height: 14)
        table.selectionHighlightStyle = .none
        table.usesAutomaticRowHeights = true
        table.allowsColumnResizing = true
        table.style = .plain

        let column = NSTableColumn(identifier: .init("main"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)

        let scrollView = NSScrollView()
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = false
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        context.coordinator.table = table
        context.coordinator.scrollView = scrollView
        context.coordinator.observeTop()
        TranscriptProbe.shared.adopt(scrollView)
        ScrollStyler.apply(to: scrollView, background: .textBackgroundColor, knob: .tertiaryLabelColor)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.store = store
        context.coordinator.refresh(forceScroll: context.coordinator.anchor != store.scrollAnchorId)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var store: AppStore
        weak var table: NSTableView?
        weak var scrollView: NSScrollView?
        private var items: [TranscriptItem] = []
        private var signatures: [String] = []
        var anchor = -1
        private var topObserver: NSObjectProtocol?

        init(store: AppStore) {
            self.store = store
        }

        /// Loads the previous page when the top is reached, like the SwiftUI list did.
        func observeTop() {
            guard let scrollView, topObserver == nil else { return }
            scrollView.contentView.postsBoundsChangedNotifications = true
            topObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let scrollView = self.scrollView else { return }
                    let top = scrollView.contentView.bounds.minY
                    if top < 40, self.store.hiddenRowCount > 0 { self.store.loadEarlierRows() }
                }
            }
        }

        // MARK: Data

        private func build() -> [TranscriptItem] {
            var items: [TranscriptItem] = []
            if store.messages.isEmpty && store.streamingText.isEmpty {
                items.append(.emptyState)
            }
            if store.hiddenRowCount > 0 {
                items.append(.loadEarlier(hidden: store.hiddenRowCount))
            }
            for row in store.visibleRows {
                switch row {
                case let .message(message): items.append(.message(message))
                case let .workflow(workflow): items.append(.workflow(workflow))
                }
            }
            for notice in store.notices { items.append(.notice(notice)) }
            if !store.streamingText.isEmpty { items.append(.streaming(store.streamingText)) }
            if store.isStreaming { items.append(.working) }
            return items
        }

        func refresh(forceScroll: Bool) {
            guard let table else { return }
            let next = build()
            let nextIDs = next.map(\.id)
            let nextSignatures = next.map(\.signature)

            if nextIDs != items.map(\.id) {
                items = next
                signatures = nextSignatures
                table.reloadData()
                if forceScroll { scrollToBottom() }
                return
            }

            // Same rows, different content: redraw just those.
            let changed = IndexSet(
                nextSignatures.indices.filter { nextSignatures[$0] != signatures[safe: $0] }
            )
            items = next
            signatures = nextSignatures
            if !changed.isEmpty {
                table.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(integer: 0))
            }
            if forceScroll { scrollToBottom() }
        }

        private func scrollToBottom() {
            guard let table, !items.isEmpty else { return }
            anchor = store.scrollAnchorId
            table.scrollRowToVisible(items.count - 1)
            // A row that was just recycled still reports its old height; ask again once the
            // layout has settled (the same idea as ScrollSettle, at the table level).
            DispatchQueue.main.async { [weak self] in
                guard let self, let table = self.table, !self.items.isEmpty else { return }
                table.scrollRowToVisible(self.items.count - 1)
            }
        }

        // MARK: NSTableViewDataSource / Delegate

        func numberOfRows(in tableView: NSTableView) -> Int { items.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let cell = tableView.makeView(withIdentifier: Cell.reuseID, owner: nil) as? Cell ?? Cell()
            cell.identifier = Cell.reuseID
            guard items.indices.contains(row) else { return cell }
            cell.show(items[row], store: store) { [weak self] in
                self?.store.loadEarlierRows()
            }
            return cell
        }

        func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {}

        /// Reaching the top of the page loads the next one, like the SwiftUI version did.
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    }

    // MARK: Cell

    @MainActor
    final class Cell: NSTableCellView {
        static let reuseID = NSUserInterfaceItemIdentifier("transcript-cell")
        private let host = NSHostingView(rootView: AnyView(EmptyView()))

        init() {
            super.init(frame: .zero)
            host.translatesAutoresizingMaskIntoConstraints = false
            host.sizingOptions = [.intrinsicContentSize]
            addSubview(host)
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
                host.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
                host.topAnchor.constraint(equalTo: topAnchor),
                host.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        func show(_ item: TranscriptItem, store: AppStore, onLoadEarlier: @escaping () -> Void) {
            host.rootView = AnyView(rowView(item, store: store, onLoadEarlier: onLoadEarlier))
        }

        @ViewBuilder
        private func rowView(
            _ item: TranscriptItem,
            store: AppStore,
            onLoadEarlier: @escaping () -> Void
        ) -> some View {
            switch item {
            case .emptyState:
                Text("Pick a session on the left, or start a new one.")
                    .foregroundStyle(.secondary)
                    .padding(.top, 40)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case let .loadEarlier(hidden):
                Button(action: onLoadEarlier) {
                    Text("Load \(min(hidden, AppStore.pageSize)) earlier entries")
                        .font(AppFont.ui(10.5))
                        .padding(.vertical, 3)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .pointerCursor()
                .frame(maxWidth: .infinity)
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
            case let .notice(notice):
                NoticeRow(notice: notice)
            case let .streaming(text):
                MessageRow(
                    message: ChatMessage(id: "streaming", role: .assistant, text: text),
                    store: store,
                    isStreaming: true
                )
            case .working:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("pi is working…").font(AppFont.ui(11)).foregroundStyle(.secondary)
                }
            }

        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
