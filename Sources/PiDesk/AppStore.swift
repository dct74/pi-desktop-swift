import Foundation
import SwiftUI
import PiDeskCore

/// Single source of truth for the window, split across `AppStore+*.swift` by topic.
///
/// The extensions are in other files, so the `@Published` properties they mutate cannot be
/// `private(set)` (Swift's setter protection is per file). All mutations stay on the main
/// actor, and views only read them.
@MainActor
final class AppStore: ObservableObject {
    enum Phase {
        case idle
        case starting
        case ready
        case failed(String)
    }

    /// Row under the pointer in the sidebar (views are stateless here: no @State).
    @Published var hoveredSessionPath: URL?

    @Published var sessions: [SessionSummary] = []
    /// Offpeak queue rows as found on disk, and when each row was last opened
    /// (`~/Library/Application Support/PiDesk/offpeak-seen.json`).
    @Published var offpeakTasks: [OffpeakTask] = []
    @Published var offpeakSeen: [String: Date] = [:]
    /// The run session of each task, by task id. Those sessions are kept out of
    /// `sessions`: they are only reachable from the queue section.
    @Published var offpeakRunSessions: [String: SessionSummary] = [:]
    @Published var selectedOffpeakTaskId: String?
    @Published var hoveredOffpeakTaskId: String?

    /// Rows the section shows: finished work leaves once it was opened.
    var visibleOffpeakTasks: [OffpeakTask] {
        OffpeakQueue.visible(offpeakTasks, seen: offpeakSeen)
    }
    @Published var messages: [ChatMessage] = []
    /// How many timeline rows are rendered; grows by `pageSize` when the top is reached.
    /// The transcript is not lazy, so this is the count that gets laid out on every pass.
    @Published var visibleRowCount = 30
    /// Bumped whenever the visible tail changes, so the list can follow it.
    @Published var scrollAnchorId = 0
    /// Target for SwiftUI's `scrollPosition`: the bottom sentinel, tagged with the
    /// anchor generation so each request is a *new* id and always scrolls.
    @Published var scrollTargetID: String?
    var settleTask: Task<Void, Never>?
    static let pageSize = 30

    /// Timeline rows for the current transcript (workflows folded, results attached).
    /// Rebuilt only when the transcript changes: it used to be computed on every
    /// access, and the list body reads it several times per render — with a long
    /// session that alone kept the main thread busy for seconds while a reply
    /// streamed in.
    @Published var rows: [TimelineRow] = []

    // Expansion state lives here because the CLT toolchain has no SwiftUI macros (@State).
    @Published var expandedThinking: Set<String> = []
    @Published var expandedWorkflows: Set<String> = []
    @Published var expandedToolCalls: Set<String> = []

    @Published var streamingText = ""
    @Published var isStreaming = false {
        didSet {
            guard oldValue != isStreaming else { return }
            let running = isStreaming
            Task { @MainActor in BackgroundActivity.shared.setRunning(running) }
        }
    }
    @Published var status = ""
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var modelLabel = ""
    @Published private(set) var models: [ModelOption] = []
    @Published private(set) var currentProvider = ""
    @Published private(set) var currentModelId = ""
    @Published private(set) var thinkingLevels: [String] = []
    @Published private(set) var currentThinking = ""
    @Published var queue = QueueSnapshot()
    @Published var treeRows: [SessionTreeRow] = []
    @Published var forkOptions: [ForkOption] = []
    @Published var autoCompaction = true
    @Published var sendAsSteer = false
    @Published var pendingImages: [PromptImage] = []
    @Published var pendingFiles: [PromptFileRef] = []
    @Published var isDropTargeted = false

    // M4: settings, updates, terminal
    @Published private(set) var updateInfo: PiUpdateInfo?
    @Published private(set) var checkingUpdates = false
    @Published var showSettings = false
    /// Drives `NavigationSplitView`'s column visibility, so the View menu command and the
    /// toolbar button agree.
    @Published var columnVisibility: NavigationSplitViewVisibility = .all

    func toggleSidebar() {
        // Same easing as the system toggle: without it the ⌃⌘S command snapped the
        // columns instead of sliding them.
        withAnimation(.easeInOut(duration: 0.22)) {
            columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
        }
    }
    @Published var windowTitle = "Pi Desk"
    @Published var showTreeSheet = false
    @Published var showPackages = false
    @Published var packages: [PiPackage] = []
    @Published var packageLog: [String] = []
    @Published var packageBusy = false
    @Published var packageSourceInput = ""
    /// Persistent text blocks extensions pinned above/below the composer.
    @Published var widgets: [ExtensionWidget] = []
    static let widgetLineLimit = 40
    @Published var showForkSheet = false
    @Published var showTerminal = false
    @Published var terminalCommand = ""
    @Published var terminalLines: [TerminalLine] = []
    @Published var terminalRunning = false
    @Published private(set) var piBinaryPath = ""

    // M5: extension dialogs, notifications, file preview
    @Published var extensionDialog: ExtensionDialog?
    @Published var extensionDialogDraft = ""
    @Published var previewFile: FilePreview?
    @Published private(set) var statusEntries: [String: String] = [:]
    /// Identifier of the code block whose Copy button currently reads "Copied".
    @Published var copiedBlockId: String?
    @Published var selectedSessionPath: URL?
    /// Height the composer's editor needs; driven by the AppKit editor so an IME candidate
    /// grows the field before it is committed.
    @Published var composerHeight: CGFloat = 20
    /// Whether the composer holds anything at all, committed text or a pending IME candidate.
    /// `composerText` stays empty until a candidate is committed, so the placeholder has to
    /// read this instead.
    @Published var composerHasContent = false
    @Published var composerText = "" {
        didSet {
            if slashSelection != 0 { slashSelection = 0 }
        }
    }
    /// Highlighted row in the `/` palette.
    @Published var slashSelection = 0
    /// Set when the palette is dismissed with Esc: it stays hidden while the
    /// composer keeps that exact text.
    @Published var slashDismissedFor: String?
    /// Extension commands, prompt templates and skills reported by pi.
    @Published private(set) var remoteCommands: [SlashCommand] = []
    /// Messages pi's extensions pushed into the conversation (notifications from
    /// `/skill-hub` and friends). They have no entry in the transcript pi stores, so
    /// they live here until the session changes.
    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let level: String
    }

    @Published var notices: [Notice] = []
    /// Tokens, context and cost of the open session.
    @Published var stats: SessionStats?
    /// DeepSeek account balance, refreshed on a timer like the TUI extension does.
    @Published var balance: DeepSeekBalance?
    var balanceFetchedAt: Date?
    var balanceTask: Task<Void, Never>?
    var usageTimer: Timer?

    var controller: PiSessionController?
    let sessionStore = SessionStore()
    let settingsStore = SettingsStore()

    init() {
        // Load synchronously: the first layout already needs the saved column width
        // and fonts, and bootstrap() runs after the window exists.
        let loaded = settingsStore.load()
        preferences = loaded
        AppFont.current = loaded.fonts
    }
    @Published private(set) var availableFontFamilies: [String] = []
    @Published private(set) var preferences = AppPreferences.default
    var currentSessionPath: URL?

    var piBinary: PiBinary? { controller?.binary }

    /// Called on quit: send SIGTERM to the pi runtime so no orphan holds the session.
    /// It does not wait for the child to exit — that is what `ChildProcessRegistry` and
    /// the quit path are for.
    func shutdown() {
        Perf.mark("shutdown.enter")
        removeSessionLease()
        settleTask?.cancel()
        usageTimer?.invalidate()
        usageTimer = nil
        balanceTask?.cancel()
        balanceTask = nil
        let controller = self.controller
        self.controller = nil
        Perf.raw("child stop start")
        controller?.stop()
        Perf.raw("child stop done")
    }

    func bootstrap() {
        Perf.mark("bootstrap.enter")
        guard controller == nil else { return }
        phase = .starting
        preferences = settingsStore.load()
        AppFont.current = preferences.fonts
        refreshPackages()

        guard let binary = locatePi() else {
            phase = .failed("Could not find the `pi` CLI. Install it with:\n  npm install -g @earendil-works/pi-coding-agent")
            return
        }

        let controller = PiSessionController(binary: binary)
        controller.onEvent = { [weak self] event in
            // RpcClient delivers events on its own queue; hop to the main actor.
            Task { @MainActor in self?.handle(event) }
        }
        self.controller = controller

        do {
            Perf.mark("pi spawn begin")
            try controller.start()
            Perf.mark("pi spawn done")
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }

        phase = .ready
        Perf.mark("phase ready")
        piBinaryPath = binary.url.path
        status = "pi \(binary.url.lastPathComponent) · \(binary.source)"
        appendTerminal("Pi Desk terminal — commands run in the session working directory.", isError: false)
        // Show the last known listing immediately; the scan replaces it a moment later.
        let cached = OffpeakQueue.splitSessions(
            sessionStore.loadSnapshot(from: sessionSnapshotURL),
            queueRoot: offpeakQueueRoot
        )
        if !cached.visible.isEmpty {
            sessions = cached.visible
            offpeakRunSessions = cached.runs
            Perf.mark("sessions from snapshot")
        }
        refreshSessions()
        // Debug/automation seam: open a named session at launch
        // (`PI_DESK_OPEN_SESSION=<path or ~-relative path>`), like `PI_DESK_PERF` for timings.
        if let raw = ProcessInfo.processInfo.environment["PI_DESK_OPEN_SESSION"], !raw.isEmpty {
            let wanted = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
                .resolvingSymlinksInPath().path
            Task { @MainActor in
                // The scan is asynchronous; give it a moment before giving up.
                for _ in 0..<20 {
                    if let match = sessions.first(where: { $0.path.resolvingSymlinksInPath().path == wanted }) {
                        await open(session: match)
                        return
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
        }
        Task {
            await refreshState()
            await refreshCatalog()
        }
        status = "New session"
    }

    /// Re-runs discovery + spawn without restarting the app (e.g. after the user
    /// fixes the pi path in Settings).
    func retryBootstrap() {
        controller?.stop()
        controller = nil
        setMessages([])
        streamingText = ""
        isStreaming = false
        updateInfo = nil
        phase = .idle
        bootstrap()
    }

    var diagnostics: String {
        let env = ProcessInfo.processInfo.environment["PATH"] ?? "(empty)"
        return """
        pi path: \(piBinaryPath.isEmpty ? "(not found)" : piBinaryPath)
        override: \(preferences.piPathOverride ?? "(none)")
        process PATH: \(env)
        child PATH: \(PiDiscovery.childPath(prepending: []))
        state: \(phase)
        """
    }

    /// Where the listing is cached between launches.
    var sessionSnapshotURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/PiDesk/sessions.json")
    }

    /// Called after the display wakes or the screen unlocks: a run may have finished (or
    /// produced a lot) while the UI was not updating.
    func refreshAfterWake() {
        Perf.mark("wake refresh")
        Task {
            await refreshState()
            await reloadMessages()
            refreshUsage(forceBalance: true)
            refreshSessions()
        }
    }

    /// Cheaper path for plain app switches: re-reading a 90 MB session list on every
    /// activation is a scan nobody asked for.
    func refreshAfterActivation() {
        // The queue section can go stale while the window sits in the background: a worker
        // may have finished, or the queue may have grown.
        refreshOffpeakTasks()
        guard !isStreaming else { return }
        Task { await refreshState() }
    }

    func refreshSessions() {
        Task {
            Perf.mark("sessions scan begin")
            let loaded = await sessionStore.listSessionsInBackground()
            Perf.mark("sessions scan done")
            let split = OffpeakQueue.splitSessions(loaded, queueRoot: offpeakQueueRoot)
            offpeakRunSessions = split.runs
            sessions = split.visible
            Perf.mark("sessions shown")
            let store = sessionStore
            let url = sessionSnapshotURL
            let snapshot = split.visible
            DispatchQueue.global(qos: .utility).async { store.saveSnapshot(snapshot, to: url) }
            refreshOffpeakTasks()
        }
    }

    // MARK: - Packages

    // MARK: - Attachments

    // MARK: - Window layout

    private static var sidebarWidthDebounce: DispatchWorkItem?

    /// Records the session column width once the divider has been resting for a
    /// moment, so a drag does not rewrite preferences on every frame.
    /// Pending debounced writes, applied before a fast quit so nothing is lost.
    var pendingSidebarWidth: Double?

    func flushPendingWrites() {
        guard let width = pendingSidebarWidth else { return }
        pendingSidebarWidth = nil
        Self.sidebarWidthDebounce?.cancel()
        guard abs(preferences.sidebarWidth - width) > 1 else { return }
        var next = preferences
        next.sidebarWidth = width
        savePreferences(next)
    }

    func noteSidebarWidth(_ width: Double) {
        guard width >= AppPreferences.sidebarWidthRange.lowerBound,
              width <= AppPreferences.sidebarWidthRange.upperBound
        else { return }
        pendingSidebarWidth = width
        Self.sidebarWidthDebounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard abs(self.preferences.sidebarWidth - width) > 1 else { return }
            var next = self.preferences
            next.sidebarWidth = width
            self.savePreferences(next)
        }
        Self.sidebarWidthDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func loadFontFamiliesIfNeeded() {
        guard availableFontFamilies.isEmpty else { return }
        availableFontFamilies = FontCatalog.availableFamilies()
    }

    // MARK: - M5 actions

    // MARK: - Sidebar actions

    func statusLine() -> String {
        let entries = statusEntries.values.filter { !$0.isEmpty }
        return entries.isEmpty ? status : "\(status) · \(entries.joined(separator: " · "))"
    }

    // MARK: - M4 actions

    func locatePi() -> PiBinary? {
        var env = ProcessInfo.processInfo.environment
        if let override = preferences.piPathOverride, !override.isEmpty {
            env["PI_DESKTOP_PI_PATH"] = override
        }
        return PiDiscovery.locate(env: env)
    }

    func savePreferences(_ next: AppPreferences) {
        preferences = next
        AppFont.current = next.fonts
        settingsStore.save(next)
        if let binary = locatePi() {
            piBinaryPath = binary.url.path
        } else if next.piPathOverride != nil {
            status = "That path is not an executable pi binary"
        }
    }

    func checkPiUpdates() {
        guard !checkingUpdates else { return }
        checkingUpdates = true
        status = "Checking for pi updates…"
        Task {
            let info: PiUpdateInfo
            if let binary = locatePi() {
                info = await UpdateChecker.check(executable: binary.url)
            } else {
                info = PiUpdateInfo(currentVersion: nil, latestVersion: await UpdateChecker.latestPiVersion())
            }
            updateInfo = info
            checkingUpdates = false
            switch (info.currentVersion, info.latestVersion) {
            case let (current?, latest?):
                status = info.updateAvailable ? "pi \(latest) available (installed \(current))" : "pi \(current) is up to date"
            case (nil, let latest?):
                status = "pi binary not found · latest release \(latest)"
            default:
                status = "Could not reach pi.dev"
            }
        }
    }

    func appendTerminal(_ text: String, isError: Bool) {
        terminalLines.append(TerminalLine(text: text, isError: isError))
        if terminalLines.count > 500 {
            terminalLines.removeFirst(terminalLines.count - 500)
        }
    }

    // MARK: - M3 actions

    // MARK: - Slash palette

    /// Runs the highlighted row. Returns false when the palette is not showing, so
    /// the caller can submit the composer instead.
    @discardableResult

    // MARK: - Usage bar

    static func formatTokens(_ count: Int) -> String {
        switch count {
        case ..<1_000: return "\(count)"
        case ..<10_000: return String(format: "%.1fk", Double(count) / 1_000)
        case ..<1_000_000: return "\(count / 1_000)k"
        default: return String(format: "%.1fM", Double(count) / 1_000_000)
        }
    }

    // MARK: - Commands

    func refreshState() async {
        guard let controller else { return }
        do {
            let state = try await controller.state()
            if let model = state["model"] as? JsonObject {
                let id = (model["id"] as? String) ?? ""
                let provider = (model["provider"] as? String) ?? ""
                modelLabel = provider.isEmpty ? id : "\(id) · \(provider)"
            }
            isStreaming = (state["isStreaming"] as? Bool) ?? false
            autoCompaction = (state["autoCompactionEnabled"] as? Bool) ?? autoCompaction
            currentThinking = (state["thinkingLevel"] as? String) ?? currentThinking
            if let model = state["model"] as? JsonObject {
                currentProvider = (model["provider"] as? String) ?? ""
                currentModelId = (model["id"] as? String) ?? ""
            }
            if let pending = state["pendingMessageCount"] as? Int, pending == 0 {
                queue = QueueSnapshot()
            }
            if let sessionFile = state["sessionFile"] as? String, !sessionFile.isEmpty {
                currentSessionPath = URL(fileURLWithPath: sessionFile)
            }
        } catch {
            status = error.localizedDescription
        }
    }

    func refreshCatalog() async {
        guard let controller else { return }
        do {
            Perf.mark("catalog begin")
            models = try await controller.availableModels()
        } catch {
            status = error.localizedDescription
        }
        do {
            thinkingLevels = try await controller.thinkingLevels()
            remoteCommands = (try? await controller.commands()) ?? []
            Perf.mark("catalog done")
            if let fresh = try? await controller.stats() { stats = fresh }
            startUsageTimer()
            refreshBalance()
        } catch {
            // Levels are cosmetic; keep whatever we had.
        }
    }

    func reloadMessages() async {
        guard let controller else { return }
        do {
            setMessages(try await controller.messages())
        } catch {
            status = error.localizedDescription
        }
    }

    func handle(_ event: PiSessionEvent) {
        switch event {
        case .agentStarted:
            isStreaming = true
            streamingText = ""

        case let .textDelta(delta):
            // A batch can arrive just after the run ended (a drain that was already in
            // flight): without this the tail of a finished reply sits on screen as a live
            // "streaming" bubble until the next run.
            guard isStreaming else { return }
            // Follow the reply as it streams: a single bump on the first delta left
            // everything after it below the fold.
            pinTranscriptToBottom()
            streamingText += delta

        case .thinkingDelta:
            break

        case let .queueUpdated(snapshot):
            queue = snapshot

        case let .compacted(summary):
            status = summary
            Task { await reloadMessages() }

        case let .extensionDialog(dialog):
            extensionDialogDraft = ExtensionUIRequestDefaults.initialText(for: dialog)
            extensionDialog = dialog
            if let timeoutMs = dialog.timeoutMs, timeoutMs > 0 {
                let id = dialog.id
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) { [weak self] in
                    guard let self, self.extensionDialog?.id == id else { return }
                    self.answerExtensionDialog(value: nil, confirmed: nil)
                }
            }

        case let .extensionNotify(message, level):
            // Shown in the transcript as well: a one-line status would truncate the
            // multi-line output commands like /skill-hub produce.
            status = message
            // Repeating the same line every turn buries the transcript: an extension that
            // notifies on `agent_end` produced a column of identical rows. Keep the last
            // one and refresh it instead.
            if let last = notices.last, last.text == message, last.level == level {
                notices[notices.count - 1] = Notice(text: message, level: level)
            } else {
                notices.append(Notice(text: message, level: level))
            }
            if notices.count > 40 { notices.removeFirst(notices.count - 40) }

        case let .status(text):
            status = text

        case let .extensionTitle(title):
            windowTitle = title.isEmpty ? "Pi Desk" : title

        case let .extensionEditorText(text):
            composerText = text

        case let .extensionWidget(widget):
            applyWidget(widget)

        case .agentFinished:
            isStreaming = false
            streamingText = ""
            Task {
                await reloadMessages()
                // The finished reply is new content at the end of the transcript.
                settleTranscriptAtBottom()
                await refreshState()
                refreshSessions()
            }

        case .sessionChanged:
            Task { await refreshState() }

        case let .closed(reason):
            isStreaming = false
            phase = .failed(reason)

        case let .failure(message):
            isStreaming = false
            status = message
        }
    }
}