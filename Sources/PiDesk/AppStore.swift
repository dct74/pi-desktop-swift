import Foundation
import SwiftUI
import PiDeskCore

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
    @Published private(set) var sessions: [SessionSummary] = []
    @Published private(set) var messages: [ChatMessage] = []
    /// How many timeline rows are rendered; grows by `pageSize` when the top is reached.
    @Published private(set) var visibleRowCount = 60
    /// Bumped whenever the visible tail changes, so the list can follow it.
    @Published private(set) var scrollAnchorId = 0
    /// Target for SwiftUI's `scrollPosition`: the bottom sentinel, tagged with the
    /// anchor generation so each request is a *new* id and always scrolls.
    @Published var scrollTargetID: String?
    private var settleTask: Task<Void, Never>?
    static let pageSize = 60

    /// Timeline rows for the current transcript (workflows folded, results attached).
    /// Rebuilt only when the transcript changes: it used to be computed on every
    /// access, and the list body reads it several times per render — with a long
    /// session that alone kept the main thread busy for seconds while a reply
    /// streamed in.
    @Published private(set) var rows: [TimelineRow] = []

    var visibleRows: [TimelineRow] {
        let all = rows
        return all.count <= visibleRowCount ? all : Array(all.suffix(visibleRowCount))
    }

    var hiddenRowCount: Int {
        max(0, rows.count - visibleRowCount)
    }

    private func setMessages(_ newMessages: [ChatMessage]) {
        messages = newMessages
        rows = TimelineBuilder.build(newMessages)
    }

    /// Ask the transcript to scroll to its end.
    func pinTranscriptToBottom() {
        scrollAnchorId += 1
        scrollTargetID = "bottom-\(scrollAnchorId)"
    }

    /// Keeps asking until the transcript really sits at the end.
    ///
    /// A lazy stack lays rows out a few at a time, so a single scroll request stops
    /// wherever the document happened to end at that moment — a long session needed a
    /// lot of wheel scrolling afterwards. This repeats the request until the scroll view
    /// reports the bottom, without assuming a row or screen count.
    func settleTranscriptAtBottom() {
        Perf.raw("settle.start")
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            var previousOrigin: CGFloat = -1
            var previousHeight: CGFloat = -1
            var stableChecks = 0
            // Each request makes SwiftUI lay the transcript out again, which is costly
            // on a huge session; a handful of attempts is enough, and no progress means
            // we are as far down as this transcript goes.
            for _ in 0..<20 {
                if Task.isCancelled { return }
                pinTranscriptToBottom()
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let state = TranscriptProbe.shared.state else { continue }
                // A lazy stack reports the height of what it has laid out so far, so
                // "origin == maxY" can be true while most of the session is still
                // unmaterialised. Only stop once the height has stopped growing.
                let heightSettled = abs(state.maxY - previousHeight) < 1
                if heightSettled, TranscriptProbe.shared.isAtBottom {
                    stableChecks += 1
                    if stableChecks >= 3 {
                        Perf.raw("settle.end")
                        return
                    }
                } else {
                    stableChecks = 0
                    // The user scrolled up, or nothing moved at all: stop poking the
                    // layout, it only keeps the main thread busy.
                    if previousOrigin >= 0, state.origin < previousOrigin - 8 { return }
                    if previousOrigin >= 0, abs(state.origin - previousOrigin) < 1 { return }
                }
                previousOrigin = state.origin
                previousHeight = state.maxY
            }
        }
    }

    func loadEarlierRows() {
        guard hiddenRowCount > 0 else { return }
        visibleRowCount += Self.pageSize
    }

    /// Called after the list has paged so the view can re-anchor.
    func noteContentChanged() {
        pinTranscriptToBottom()
    }

    func resetPaging() {
        widgets.removeAll()
        visibleRowCount = Self.pageSize
        expandedThinking.removeAll()
        expandedWorkflows.removeAll()
        expandedToolCalls.removeAll()
    }

    // Expansion state lives here because the CLT toolchain has no SwiftUI macros (@State).
    @Published private(set) var expandedThinking: Set<String> = []
    @Published private(set) var expandedWorkflows: Set<String> = []
    @Published private(set) var expandedToolCalls: Set<String> = []

    func markCopied(_ blockId: String) {
        copiedBlockId = blockId
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.copiedBlockId == blockId else { return }
            self.copiedBlockId = nil
        }
    }

    func toggleThinking(_ id: String) { toggle(&expandedThinking, id) }
    func toggleWorkflow(_ id: String) { toggle(&expandedWorkflows, id) }
    func toggleToolCall(_ id: String) { toggle(&expandedToolCalls, id) }

    private func toggle(_ set: inout Set<String>, _ value: String) {
        let snapshot = set
        if snapshot.contains(value) {
            set.remove(value)
        } else {
            set.insert(value)
        }
        objectWillChange.send()
    }
    @Published private(set) var streamingText = ""
    @Published private(set) var isStreaming = false {
        didSet {
            guard oldValue != isStreaming else { return }
            let running = isStreaming
            Task { @MainActor in BackgroundActivity.shared.setRunning(running) }
        }
    }
    @Published private(set) var status = ""
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var modelLabel = ""
    @Published private(set) var models: [ModelOption] = []
    @Published private(set) var currentProvider = ""
    @Published private(set) var currentModelId = ""
    @Published private(set) var thinkingLevels: [String] = []
    @Published private(set) var currentThinking = ""
    @Published private(set) var queue = QueueSnapshot()
    @Published private(set) var treeRows: [SessionTreeRow] = []
    @Published private(set) var forkOptions: [ForkOption] = []
    @Published private(set) var autoCompaction = true
    @Published var sendAsSteer = false
    @Published private(set) var pendingImages: [PromptImage] = []
    @Published private(set) var pendingFiles: [PromptFileRef] = []
    @Published var isDropTargeted = false

    // M4: settings, updates, terminal
    @Published private(set) var updateInfo: PiUpdateInfo?
    @Published private(set) var checkingUpdates = false
    @Published var showSettings = false
    @Published var windowTitle = "Pi Desk"
    @Published var showTreeSheet = false
    @Published var showPackages = false
    @Published private(set) var packages: [PiPackage] = []
    @Published private(set) var packageLog: [String] = []
    @Published private(set) var packageBusy = false
    @Published var packageSourceInput = ""
    /// Persistent text blocks extensions pinned above/below the composer.
    @Published private(set) var widgets: [ExtensionWidget] = []
    static let widgetLineLimit = 40
    @Published var showForkSheet = false
    @Published var showTerminal = false
    @Published var terminalCommand = ""
    @Published private(set) var terminalLines: [TerminalLine] = []
    @Published private(set) var terminalRunning = false
    @Published private(set) var piBinaryPath = ""

    // M5: extension dialogs, notifications, file preview
    @Published var extensionDialog: ExtensionDialog?
    @Published var extensionDialogDraft = ""
    @Published var previewFile: FilePreview?
    @Published private(set) var statusEntries: [String: String] = [:]
    /// Identifier of the code block whose Copy button currently reads "Copied".
    @Published private(set) var copiedBlockId: String?
    @Published var selectedSessionPath: URL?
    @Published var composerText = "" {
        didSet {
            if slashSelection != 0 { slashSelection = 0 }
        }
    }
    /// Highlighted row in the `/` palette.
    @Published var slashSelection = 0
    /// Set when the palette is dismissed with Esc: it stays hidden while the
    /// composer keeps that exact text.
    @Published private(set) var slashDismissedFor: String?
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

    @Published private(set) var notices: [Notice] = []
    /// Tokens, context and cost of the open session.
    @Published private(set) var stats: SessionStats?
    /// DeepSeek account balance, refreshed on a timer like the TUI extension does.
    @Published private(set) var balance: DeepSeekBalance?
    private var balanceFetchedAt: Date?
    private var balanceTask: Task<Void, Never>?
    private var usageTimer: Timer?

    private var controller: PiSessionController?
    private let sessionStore = SessionStore()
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
    private var currentSessionPath: URL?

    var piBinary: PiBinary? { controller?.binary }

    /// Called on quit: stop the pi runtime so no orphan holds the session. The stop
    /// joins the child process, so it must not run on the main thread — otherwise the
    /// app hangs between the quit request and the process actually exiting.
    func shutdown() {
        Perf.mark("shutdown.enter")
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
        let cached = sessionStore.loadSnapshot(from: sessionSnapshotURL)
        if !cached.isEmpty {
            sessions = cached
            Perf.mark("sessions from snapshot")
        }
        refreshSessions()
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
    private var sessionSnapshotURL: URL {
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
        guard !isStreaming else { return }
        Task { await refreshState() }
    }

    func refreshSessions() {
        Task {
            Perf.mark("sessions scan begin")
            let loaded = await sessionStore.listSessionsInBackground()
            Perf.mark("sessions scan done")
            sessions = loaded
            Perf.mark("sessions shown")
            let store = sessionStore
            let url = sessionSnapshotURL
            DispatchQueue.global(qos: .utility).async { store.saveSnapshot(loaded, to: url) }
        }
    }

    func open(session: SessionSummary) async {
        guard let controller else { return }
        guard currentSessionPath != session.path else { return }
        currentSessionPath = session.path
        selectedSessionPath = session.path
        notices = []
        setMessages([])
        streamingText = ""
        isStreaming = false
        resetPaging()
        status = "Opening \(session.title)…"
        do {
            try await controller.switchSession(path: session.path)
            setMessages(try await controller.messages())
            pinTranscriptToBottom()
            await refreshState()
            settleTranscriptAtBottom()
            status = session.cwd
        } catch {
            status = error.localizedDescription
        }
    }

    func startNewSession() {
        guard let controller else { return }
        Task {
            do {
                try await controller.newSession()
                currentSessionPath = nil
                selectedSessionPath = nil
                notices = []
                setMessages([])
                streamingText = ""
                resetPaging()
                await refreshState()
                status = "New session"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func send() {
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        // `/model deepseek-v4` and friends must never reach pi as a chat message:
        // the RPC prompt path has no notion of slash commands, so it would start a
        // run on the literal text and sit there "working".
        if runSlashCommandLine(text) { return }
        guard let controller else { return }
        let hasContent = !text.isEmpty || !pendingFiles.isEmpty || !pendingImages.isEmpty
        guard hasContent else { return }
        // pi only accepts images when a run starts; queueing is text-only.
        if isStreaming && !pendingImages.isEmpty {
            status = "Images cannot be queued while pi is running — send them when it finishes"
            return
        }

        let images = pendingImages
        let files = pendingFiles
        let composed = AttachmentLoader.composePrompt(text: text, files: files)
        composerText = ""
        pendingImages = []
        pendingFiles = []
        let wasStreaming = isStreaming
        if !wasStreaming { isStreaming = true }
        streamingText = ""
        // Through setMessages: `rows` is the cached timeline the list renders, so a
        // bare append would stay invisible until the transcript reloaded.
        setMessages(messages + [ChatMessage(id: "local-\(UUID().uuidString)", role: .user, text: composed)])
        // The transcript is about to grow: pin it or the new message sits below the fold.
        pinTranscriptToBottom()

        let steer = sendAsSteer
        Task {
            do {
                if wasStreaming {
                    try await controller.sendPromptWhileStreaming(composed, behavior: steer ? .steer : .followUp)
                    status = steer ? "Queued (steer) — delivered after the current tool calls" : "Queued (follow-up)"
                } else {
                    try await controller.sendPrompt(composed, images: images)
                }
                // Extension commands and prompt templates resolve without an agent
                // run, so no `agent_finished` ever arrives and the optimistic
                // "working" state would stick forever. Re-read what pi actually says.
                if isStreaming { await refreshState() }
            } catch {
                isStreaming = false
                status = error.localizedDescription
            }
        }
    }

    // MARK: - Packages

    func refreshPackages() {
        packages = PackageCatalog.load(settingsURL: PackageCatalog.settingsURL())
    }

    func installPackage() {
        let source = packageSourceInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return }
        packageSourceInput = ""
        runPackageCommand(["install", source], label: "Install \(source)")
    }

    func removePackage(_ package: PiPackage) {
        runPackageCommand(["remove", package.source], label: "Remove \(package.source)")
    }

    func updatePackages() {
        runPackageCommand(["update"], label: "Update all packages")
    }

    /// Runs `pi install|remove|update` and folds stdout/stderr into the panel log.
    private func runPackageCommand(_ arguments: [String], label: String) {
        guard !packageBusy, let binary = locatePi() else {
            if locatePi() == nil { packageLog.append("pi binary not found") }
            return
        }
        packageBusy = true
        appendPackageLog("$ pi \(arguments.joined(separator: " "))")
        Task {
            let result = await ShellRunner.run(
                binary.url,
                arguments: arguments,
                currentDirectory: URL(fileURLWithPath: NSHomeDirectory()),
                environment: packageCommandEnvironment(binary: binary),
                timeout: 180
            )
            let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !stdout.isEmpty { appendPackageLog(stdout) }
            if !stderr.isEmpty { appendPackageLog(stderr) }
            appendPackageLog(result.timedOut ? "timed out" : "\(label): exit \(result.status)")
            packageBusy = false
            refreshPackages()
        }
    }

    /// pi spawns node for its own package operations; keep the child PATH intact.
    private func packageCommandEnvironment(binary: PiBinary) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = PiDiscovery.childPath(prepending: [binary.url.deletingLastPathComponent().path])
        return env
    }

    func clearPackageLog() {
        packageLog.removeAll()
    }

    private func appendPackageLog(_ line: String) {
        packageLog.append(line)
        if packageLog.count > 400 {
            packageLog.removeFirst(packageLog.count - 400)
        }
    }

    // MARK: - Attachments

    func addAttachments(urls: [URL]) {
        guard !urls.isEmpty else { return }
        var rejections: [String] = []
        for outcome in AttachmentLoader.load(urls: urls) {
            switch outcome {
            case let .image(image):
                pendingImages.append(image)
            case let .file(file):
                if !pendingFiles.contains(where: { $0.path == file.path }) {
                    pendingFiles.append(file)
                }
            case let .rejected(reason):
                rejections.append(reason)
            }
        }
        if !rejections.isEmpty {
            status = rejections.joined(separator: " · ")
        } else {
            let total = pendingImages.count + pendingFiles.count
            status = total == 0 ? status : "\(total) attachment\(total == 1 ? "" : "s") ready"
        }
    }

    func pickAttachments() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Attach files to the prompt"
        guard panel.runModal() == .OK else { return }
        addAttachments(urls: panel.urls)
    }

    func removeAttachment(id: String) {
        pendingImages.removeAll { $0.id == id }
        pendingFiles.removeAll { $0.id == id }
    }

    func abort() {
        guard let controller else { return }
        Task { try? await controller.abort() }
    }

    // MARK: - Window layout

    private static var sidebarWidthDebounce: DispatchWorkItem?

    /// Records the session column width once the divider has been resting for a
    /// moment, so a drag does not rewrite preferences on every frame.
    /// Pending debounced writes, applied before a fast quit so nothing is lost.
    private var pendingSidebarWidth: Double?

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

    /// `setWidget` is fire-and-forget: same key replaces, no lines removes.
    func applyWidget(_ widget: ExtensionWidget) {
        guard !widget.lines.isEmpty else {
            widgets.removeAll { $0.key == widget.key }
            return
        }
        let capped = widget.capped(to: Self.widgetLineLimit)
        if let index = widgets.firstIndex(where: { $0.key == widget.key }) {
            widgets[index] = capped
        } else {
            widgets.append(capped)
        }
    }

    func answerExtensionDialog(value: String?, confirmed: Bool?) {
        guard let dialog = extensionDialog, let controller else { return }
        controller.respond(to: dialog.id, value: value, confirmed: confirmed)
        extensionDialog = nil
        extensionDialogDraft = ""
    }

    func preview(_ path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        previewFile = FilePreview.load(path: expanded)
    }

    // MARK: - Sidebar actions

    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        status = text.count > 60 ? "Copied" : "Copied: \(text)"
    }

    /// pi renames the active session, so open it first, then rename.
    func rename(_ session: SessionSummary) {
        let alert = NSAlert()
        alert.messageText = "Rename session"
        alert.informativeText = "The name is stored as a session_info entry in the transcript."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = session.title
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            status = "Rename cancelled: empty name"
            return
        }

        Task {
            do {
                if currentSessionPath != session.path {
                    await open(session: session)
                }
                guard let controller else { return }
                try await controller.setSessionName(name)
                if let index = sessions.firstIndex(where: { $0.path == session.path }) {
                    let old = sessions[index]
                    sessions[index] = SessionSummary(
                        id: old.id,
                        path: old.path,
                        cwd: old.cwd,
                        title: name,
                        modified: old.modified,
                        size: old.size,
                        messageCount: old.messageCount,
                        isNamed: true
                    )
                }
                status = "Renamed to \(name)"
                refreshSessions()
            } catch {
                status = "Rename failed: \(error.localizedDescription)"
            }
        }
    }

    /// Opens the session first (forking applies to the active session) and shows
    /// the fork chooser.
    func forkFromSession(_ session: SessionSummary) {
        Task {
            if currentSessionPath != session.path {
                await open(session: session)
            }
            loadForkOptions()
            showForkSheet = true
        }
    }

    /// Deleting a session removes the JSONL file; confirmed via a modal alert.
    func confirmDelete(_ session: SessionSummary) {
        let alert = NSAlert()
        alert.messageText = "Delete this session?"
        alert.informativeText = "\(session.title)\n\n\(session.path.path)\n\nThe transcript file is removed from disk. This cannot be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            try FileManager.default.removeItem(at: session.path)
            if currentSessionPath == session.path {
                currentSessionPath = nil
                selectedSessionPath = nil
                setMessages([])
            }
            sessions.removeAll { $0.path == session.path }
            status = "Deleted \(session.title)"
        } catch {
            status = "Could not delete session: \(error.localizedDescription)"
        }
    }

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

    var terminalDirectory: URL {
        if let path = currentSessionPath?.deletingLastPathComponent() {
            _ = path
        }
        if let session = sessions.first(where: { $0.path == currentSessionPath }), !session.cwd.isEmpty {
            return URL(fileURLWithPath: session.cwd)
        }
        return URL(fileURLWithPath: NSHomeDirectory())
    }

    func runTerminalCommand() {
        let command = terminalCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, !terminalRunning else { return }
        terminalCommand = ""
        appendTerminal("$ \(command)", isError: false)
        terminalRunning = true
        let directory = terminalDirectory

        Task {
            let result = await ShellRunner.runShellCommand(command, currentDirectory: directory)
            let output = result.stdout.trimmingCharacters(in: .newlines)
            let error = result.stderr.trimmingCharacters(in: .newlines)
            if !output.isEmpty { appendTerminal(output, isError: false) }
            if !error.isEmpty { appendTerminal(error, isError: true) }
            if result.timedOut {
                appendTerminal("[timed out]", isError: true)
            } else if result.status != 0 {
                appendTerminal("[exit \(result.status)]", isError: true)
            }
            terminalRunning = false
        }
    }

    func clearTerminal() {
        terminalLines.removeAll()
    }

    private func appendTerminal(_ text: String, isError: Bool) {
        terminalLines.append(TerminalLine(text: text, isError: isError))
        if terminalLines.count > 500 {
            terminalLines.removeFirst(terminalLines.count - 500)
        }
    }

    // MARK: - M3 actions

    // MARK: - Slash palette

    struct SlashEntry: Identifiable {
        enum Payload {
            case command(SlashCommand)
            case model(ModelOption)
            case thinking(String)
        }

        let id: String
        /// What the row shows above the summary.
        let title: String
        let detail: String
        let badge: String
        let payload: Payload
    }

    var slashEntries: [SlashEntry] {
        let text = composerText
        guard text.hasPrefix("/"), slashDismissedFor != text else { return [] }
        let argument = SlashPalette.argument(text)?.trimmingCharacters(in: .whitespaces) ?? ""

        switch SlashPalette.word(text) {
        case "model" where !SlashPalette.isTypingCommand(text):
            return models
                .filter { argument.isEmpty || "\($0.provider)/\($0.id)".localizedCaseInsensitiveContains(argument) }
                .map {
                    SlashEntry(
                        id: "model:\($0.provider)/\($0.id)",
                        title: "\($0.provider)/\($0.id)",
                        detail: $0.name,
                        badge: "model",
                        payload: .model($0)
                    )
                }
        case "thinking" where !SlashPalette.isTypingCommand(text):
            return thinkingLevels
                .filter { argument.isEmpty || $0.localizedCaseInsensitiveContains(argument) }
                .map {
                    SlashEntry(id: "thinking:\($0)", title: $0, detail: "", badge: "thinking", payload: .thinking($0))
                }
        default:
            guard SlashPalette.isTypingCommand(text) else { return [] }
            return SlashPalette.filter(SlashPalette.local + remoteCommands, typed: text).map {
                SlashEntry(
                    id: $0.id,
                    title: "/\($0.name)",
                    detail: $0.summary,
                    badge: $0.badge,
                    payload: .command($0)
                )
            }
        }
    }

    var isSlashPaletteVisible: Bool { !slashEntries.isEmpty }

    func moveSlashSelection(_ delta: Int) {
        let count = slashEntries.count
        guard count > 0 else { return }
        slashSelection = (slashSelection + delta + count) % count
    }

    func dismissSlashPalette() {
        slashDismissedFor = composerText
        slashSelection = 0
    }

    /// Runs the highlighted row. Returns false when the palette is not showing, so
    /// the caller can submit the composer instead.
    @discardableResult
    func acceptSlashSelection() -> Bool {
        let entries = slashEntries
        guard !entries.isEmpty else { return false }
        runSlash(entries[min(slashSelection, entries.count - 1)])
        return true
    }

    func runSlash(_ entry: SlashEntry) {
        slashSelection = 0
        slashDismissedFor = nil
        switch entry.payload {
        case .model(let model):
            composerText = ""
            selectModel(model)
        case .thinking(let level):
            composerText = ""
            selectThinkingLevel(level)
        case .command(let command):
            guard command.isLocal else {
                // pi expands `/name args` itself, so hand the text over and let the
                // user add arguments before pressing Return again.
                composerText = "/\(command.name) "
                return
            }
            composerText = ""
            performLocal(command.name)
        }
    }

    /// Actions Pi Desk performs itself, shared by the palette and typed commands.
    private func performLocal(_ name: String) {
        switch name {
        case "model": composerText = "/model "
        case "thinking": composerText = "/thinking "
        case "compact": compactContext()
        case "fork": loadForkOptions()
        case "clone": cloneCurrentSession()
        case "tree": loadSessionTree()
        case "new": startNewSession()
        case "copy": copyLastReply()
        case "settings": showSettings = true
        case "packages": showPackages = true
        case "quit": quit()
        default: break
        }
    }

    /// Runs `/name args` typed into the composer. Returns true when the text was one of
    /// Pi Desk's own commands and has been consumed.
    private func runSlashCommandLine(_ text: String) -> Bool {
        guard text.hasPrefix("/") else { return false }
        let word = SlashPalette.word(text)
        guard SlashPalette.local.contains(where: { $0.name == word }) else { return false }
        let argument = (SlashPalette.argument(text) ?? "").trimmingCharacters(in: .whitespaces)

        switch word {
        case "model" where !argument.isEmpty:
            composerText = ""
            guard let model = SlashPalette.matchModel(argument, in: models) else {
                status = "No model matching “\(argument)” — type /model to pick one"
                return true
            }
            selectModel(model)
        case "thinking" where !argument.isEmpty:
            composerText = ""
            guard let level = SlashPalette.matchLevel(argument, in: thinkingLevels) else {
                status = "No thinking level “\(argument)” — type /thinking to pick one"
                return true
            }
            selectThinkingLevel(level)
        default:
            composerText = ""
            performLocal(word)
        }
        return true
    }

    private func copyLastReply() {
        let text = messages.last { $0.role == .assistant }?.text ?? ""
        guard !text.isEmpty else {
            status = "No reply to copy"
            return
        }
        copyToPasteboard(text)
    }

    private func quit() {
        ChildProcessRegistry.terminateAll()
        _exit(0)
    }

    // MARK: - Usage bar

    var showsUsageBar: Bool { stats != nil }

    /// Session spend in yuan for DeepSeek models (official CNY pricing), otherwise
    /// pi's own USD estimate.
    var sessionCostText: String? {
        guard let stats else { return nil }
        if DeepSeekPricing.meters(currentModelId) {
            let yuan = DeepSeekPricing.sessionCostCNY(
                input: stats.input,
                cacheRead: stats.cacheRead,
                output: stats.output,
                modelId: currentModelId
            )
            return DeepSeekAccount.formatCost(yuan)
        }
        return stats.cost > 0 ? String(format: "$%.3f", stats.cost) : nil
    }

    var contextText: String? {
        guard let stats, stats.contextWindow > 0 else { return nil }
        let auto = autoCompaction ? " (auto)" : ""
        let window = Self.formatTokens(stats.contextWindow)
        guard let percent = stats.contextPercent else { return "?/\(window)\(auto)" }
        return String(format: "%.1f%%", percent) + "/\(window)\(auto)"
    }

    /// Amber above 70%, red above 90% — the same thresholds as the TUI footer.
    var contextPercentValue: Double? { stats?.contextPercent }

    var cacheHitText: String? {
        guard let rate = stats?.cacheHitRate else { return nil }
        return String(format: "CH %.1f%%", rate * 100)
    }

    var usageTooltip: String {
        guard let stats else { return "" }
        var lines: [String] = []
        lines.append("Input \(Self.formatTokens(stats.promptTokens)) (\(Self.formatTokens(stats.cacheRead)) cached, \(Self.formatTokens(stats.cacheWrite)) written)")
        lines.append("Output \(Self.formatTokens(stats.output)) · context \(Self.formatTokens(stats.contextTokens))")
        if let cost = sessionCostText {
            let mode = DeepSeekPricing.isPeakHour() ? "peak" : "off-peak"
            lines.append(DeepSeekPricing.meters(currentModelId)
                ? "Session \(cost) at \(mode) DeepSeek prices"
                : "Session \(cost)")
        }
        if let balance {
            lines.append("Balance \(DeepSeekAccount.format(balance)) (topped up \(String(format: "%.2f", balance.toppedUp)), granted \(String(format: "%.2f", balance.granted)))")
        }
        return lines.joined(separator: "\n")
    }

    static func formatTokens(_ count: Int) -> String {
        switch count {
        case ..<1_000: return "\(count)"
        case ..<10_000: return String(format: "%.1fk", Double(count) / 1_000)
        case ..<1_000_000: return "\(count / 1_000)k"
        default: return String(format: "%.1fM", Double(count) / 1_000_000)
        }
    }

    /// Pulls tokens/context from pi and, at most once a minute, the account balance.
    func refreshUsage(forceBalance: Bool = false) {
        guard let controller else { return }
        Task {
            if let fresh = try? await controller.stats() {
                stats = fresh
            }
        }
        refreshBalance(force: forceBalance)
    }

    func refreshBalance(force: Bool = false) {
        if !force, let at = balanceFetchedAt, Date().timeIntervalSince(at) < 60 { return }
        guard DeepSeekAccount.apiKey() != nil else { return }
        guard balanceTask == nil else { return }
        balanceFetchedAt = Date()
        balanceTask = Task { [weak self] in
            let fetched = await DeepSeekAccount.fetchBalance()
            await MainActor.run {
                guard let self else { return }
                if let fetched { self.balance = fetched }
                self.balanceTask = nil
            }
        }
    }

    private func startUsageTimer() {
        usageTimer?.invalidate()
        // The TUI extension refreshes the balance every minute; keep the same rhythm.
        usageTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshUsage() }
        }
    }

    var modelsByProvider: [(provider: String, models: [ModelOption])] {
        Dictionary(grouping: models, by: \.provider)
            .map { (provider: $0.key, models: $0.value.sorted { $0.name < $1.name }) }
            .sorted { $0.provider < $1.provider }
    }

    func selectModel(_ model: ModelOption) {
        guard let controller else { return }
        Task {
            do {
                try await controller.setModel(provider: model.provider, modelId: model.id)
                await refreshState()
                status = "Model → \(model.name)"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func selectThinkingLevel(_ level: String) {
        guard let controller else { return }
        Task {
            do {
                try await controller.setThinkingLevel(level)
                await refreshState()
                status = "Thinking → \(level)"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func clearQueue() {
        guard let controller else { return }
        Task {
            do {
                let cleared = try await controller.clearQueue()
                queue = QueueSnapshot()
                status = cleared.total > 0 ? "Cleared \(cleared.total) queued message(s)" : "Queue already empty"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func compactContext() {
        guard let controller, !isStreaming else { return }
        status = "Compacting…"
        Task {
            do {
                try await controller.compact()
                status = "Context compacted"
                await reloadMessages()
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func toggleAutoCompaction() {
        guard let controller else { return }
        let next = !autoCompaction
        Task {
            do {
                try await controller.setAutoCompaction(next)
                autoCompaction = next
                status = "Auto-compaction \(next ? "on" : "off")"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func loadSessionTree() {
        guard let controller else { return }
        Task {
            do {
                treeRows = try await controller.sessionTree()
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func loadForkOptions() {
        guard let controller else { return }
        Task {
            do {
                forkOptions = try await controller.forkOptions()
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func fork(from option: ForkOption) {
        guard let controller else { return }
        Task {
            do {
                let result = try await controller.fork(entryId: option.id)
                if result.cancelled {
                    status = "Fork cancelled"
                    return
                }
                composerText = result.text
                await reloadMessages()
                await refreshState()
                refreshUsage()
                refreshSessions()
                status = "Forked — the original prompt is back in the composer"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func cloneCurrentSession() {
        guard let controller else { return }
        Task {
            do {
                let cancelled = try await controller.cloneSession()
                if cancelled {
                    status = "Clone cancelled"
                    return
                }
                await reloadMessages()
                await refreshState()
                refreshSessions()
                status = "Session cloned"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    // MARK: - Commands

    private func refreshState() async {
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

    private func reloadMessages() async {
        guard let controller else { return }
        do {
            setMessages(try await controller.messages())
        } catch {
            status = error.localizedDescription
        }
    }

    private func handle(_ event: PiSessionEvent) {
        switch event {
        case .agentStarted:
            isStreaming = true
            streamingText = ""

        case let .textDelta(delta):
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
            notices.append(Notice(text: message, level: level))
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
