import Foundation

public enum PiSessionEvent: Sendable {
    case agentStarted
    case queueUpdated(QueueSnapshot)
    case compacted(String)
    case extensionDialog(ExtensionDialog)
    case extensionNotify(message: String, level: String)
    case extensionTitle(String)
    case extensionEditorText(String)
    case extensionWidget(ExtensionWidget)
    case textDelta(String)
    case thinkingDelta(String)
    case agentFinished
    case sessionChanged
    case status(String)
    case closed(String)
    case failure(String)
}

/// Owns one `pi --mode rpc` process and turns its event stream into UI-friendly
/// callbacks. Events arrive on the RPC read thread or the delta coalescer's queue, so a
/// consumer that touches UI state has to hop to the main actor itself.
public final class PiSessionController {
    public private(set) var binary: PiBinary
    public private(set) var workingDirectory: URL
    public var onEvent: ((PiSessionEvent) -> Void)?

    private var client: RpcClient?
    private var prebuiltClient: RpcClient?
    /// Built in `init` rather than `lazy`: the first touch happens on more than one thread
    /// (read loop, request path), and two instances would lose half the reply.
    private let deltas: DeltaCoalescer

    public init(binary: PiBinary, workingDirectory: URL = URL(fileURLWithPath: NSHomeDirectory())) {
        self.binary = binary
        self.workingDirectory = workingDirectory
        self.deltas = DeltaCoalescer { _ in }
        self.deltas.connect { [weak self] text in self?.emit(.textDelta(text)) }
    }

    /// Testing seam: drive the controller with any RPC client.
    init(client: RpcClient) {
        self.binary = PiBinary(url: client.executableURL, source: "test")
        self.workingDirectory = client.workingDirectoryURL
        self.prebuiltClient = client
        self.deltas = DeltaCoalescer { _ in }
        self.deltas.connect { [weak self] text in self?.emit(.textDelta(text)) }
    }

    public var isRunning: Bool { client?.isRunning ?? false }

    public func setWorkingDirectory(_ url: URL) {
        workingDirectory = url
    }

    public func start() throws {
        if let client, client.isRunning { return }

        let client = prebuiltClient ?? RpcClient(executable: binary.url, workingDirectory: workingDirectory)
        client.onEvent = { [weak self] event in
            self?.handle(event)
        }
        client.onClose = { [weak self] reason in
            self?.emit(.closed(reason))
        }
        client.onStderr = { [weak self] text in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.lowercased().contains("error") else { return }
            self?.emit(.status(trimmed))
        }
        try client.start()
        self.client = client
    }

    public func stop() {
        client?.stop()
        client = nil
    }

    // MARK: - Commands

    public func state() async throws -> JsonObject {
        try await requireClient().request("get_state")
    }

    public func stats() async throws -> SessionStats {
        ProtocolParsers.sessionStats(from: try await requireClient().request("get_session_stats"))
    }

    public func messages() async throws -> [ChatMessage] {
        let data = try await requireClient().request("get_messages")
        let raw = (data["messages"] as? [JsonObject]) ?? []
        return MessageParser.parse(raw)
    }

    public func switchSession(path: URL) async throws {
        deltas.discard()
        _ = try await requireClient().request("switch_session", ["sessionPath": path.path])
        emit(.sessionChanged)
    }

    /// Renames the *active* session (pi stores the name as a session_info entry).
    public func setSessionName(_ name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await requireClient().request("set_session_name", ["name": trimmed])
    }

    public func newSession() async throws {
        deltas.discard()
        _ = try await requireClient().request("new_session")
        emit(.sessionChanged)
    }

    public func sendPrompt(_ text: String, images: [PromptImage] = []) async throws {
        var payload: JsonObject = ["message": text]
        if !images.isEmpty {
            payload["images"] = images.map(\.payload)
        }
        _ = try await requireClient().request("prompt", payload, timeout: 120)
    }

    public func abort() async throws {
        _ = try await requireClient().request("abort")
    }

    // MARK: - Model / thinking

    /// Extension commands, prompt templates and skills pi exposes for `/name args`.
    public func commands() async throws -> [SlashCommand] {
        let data = try await requireClient().request("get_commands")
        let raw = (data["commands"] as? [JsonObject]) ?? []
        return raw.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            let source = SlashCommand.Source(rawValue: (item["source"] as? String) ?? "") ?? .extensionCommand
            return SlashCommand(
                name: name,
                summary: (item["description"] as? String) ?? "",
                source: source
            )
        }
    }

    public func availableModels() async throws -> [ModelOption] {
        ProtocolParsers.models(from: try await requireClient().request("get_available_models"))
    }

    public func setModel(provider: String, modelId: String) async throws {
        _ = try await requireClient().request("set_model", ["provider": provider, "modelId": modelId])
    }

    public func thinkingLevels() async throws -> [String] {
        ProtocolParsers.thinkingLevels(from: try await requireClient().request("get_available_thinking_levels"))
    }

    public func setThinkingLevel(_ level: String) async throws {
        _ = try await requireClient().request("set_thinking_level", ["level": level])
    }

    // MARK: - Queue

    public func clearQueue() async throws -> QueueSnapshot {
        ProtocolParsers.queue(from: try await requireClient().request("clear_queue"))
    }

    /// While a run is active pi requires an explicit streaming behaviour.
    public func sendPromptWhileStreaming(
        _ text: String,
        behavior: StreamingBehavior,
        images: [PromptImage] = []
    ) async throws {
        var payload: JsonObject = ["message": text, "streamingBehavior": behavior.rawValue]
        if !images.isEmpty {
            payload["images"] = images.map(\.payload)
        }
        _ = try await requireClient().request("prompt", payload, timeout: 30)
    }

    // MARK: - Session structure

    public func compact(instructions: String? = nil) async throws {
        var payload: JsonObject = [:]
        if let instructions, !instructions.trimmingCharacters(in: .whitespaces).isEmpty {
            payload["instructions"] = instructions
        }
        _ = try await requireClient().request("compact", payload, timeout: 300)
    }

    public func setAutoCompaction(_ enabled: Bool) async throws {
        _ = try await requireClient().request("set_auto_compaction", ["enabled": enabled])
    }

    public func forkOptions() async throws -> [ForkOption] {
        ProtocolParsers.forkOptions(from: try await requireClient().request("get_fork_messages"))
    }

    /// Forks from a previous user message; returns the text of that message.
    @discardableResult
    public func fork(entryId: String) async throws -> (text: String, cancelled: Bool) {
        let data = try await requireClient().request("fork", ["entryId": entryId])
        return ((data["text"] as? String) ?? "", (data["cancelled"] as? Bool) ?? false)
    }

    public func cloneSession() async throws -> Bool {
        let data = try await requireClient().request("clone")
        return (data["cancelled"] as? Bool) ?? false
    }

    /// Uses `get_entries` rather than `get_tree`: see SessionTreeBuilder.
    public func sessionTree() async throws -> [SessionTreeRow] {
        SessionTreeBuilder.rows(from: try await requireClient().request("get_entries"))
    }

    // MARK: - Events

    private func handle(_ event: JsonObject) {
        guard let type = event["type"] as? String else { return }

        switch type {
        case "agent_start":
            deltas.discard()
            emit(.agentStarted)

        case "message_update":
            guard let payload = event["assistantMessageEvent"] as? JsonObject,
                  let kind = payload["type"] as? String
            else { return }
            switch kind {
            case "text_delta":
                if let delta = payload["delta"] as? String {
                    deltas.append(delta)
                }
            case "thinking_delta":
                if let delta = payload["delta"] as? String {
                    emit(.thinkingDelta(delta))
                }
            default:
                break
            }

        case "agent_end":
            deltas.flush()
            emit(.agentFinished)

        case "queue_update":
            emit(.queueUpdated(ProtocolParsers.queue(from: event)))

        case "compaction_end":
            let summary = (event["summary"] as? String) ?? "Context compacted"
            emit(.compacted(summary))

        case "extension_ui_request":
            handleExtensionUI(event)

        case "error":
            let message = (event["errorMessage"] as? String) ?? (event["message"] as? String) ?? "pi reported an error"
            emit(.failure(message))

        default:
            break
        }
    }

    /// Relays extension dialogs to the UI and answers the fire-and-forget
    /// methods directly. Unknown methods are declined so an extension never
    /// hangs waiting for a UI that does not exist.
    private func handleExtensionUI(_ event: JsonObject) {
        guard let parsed = ExtensionUIParser.parse(event) else { return }
        switch parsed.outcome {
        case let .dialog(dialog):
            emit(.extensionDialog(dialog))
        case let .notify(message, level):
            if !message.isEmpty {
                emit(.extensionNotify(message: message, level: level))
            }
        case let .status(_, text):
            if !text.isEmpty {
                emit(.status(text))
            }
        case let .title(title):
            emit(.extensionTitle(title))
        case let .editorText(text):
            emit(.extensionEditorText(text))
        case let .widget(widget):
            emit(.extensionWidget(widget))
        case let .unsupported(method):
            respondExtensionUI(
                requestId: parsed.id,
                payload: ["success": false, "error": "Unsupported extension UI capability: \(method)"]
            )
        }
    }

    /// Answers a dialog request. `value` maps to select/input/editor, `confirmed`
    /// to confirm; passing neither cancels the dialog.
    public func respond(to dialogId: String, value: String? = nil, confirmed: Bool? = nil) {
        var record: JsonObject = ["type": "extension_ui_response", "id": dialogId]
        if let value {
            record["value"] = value
        } else if let confirmed {
            record["confirmed"] = confirmed
        } else {
            record["cancelled"] = true
        }
        try? client?.send(record)
    }

    private func respondExtensionUI(requestId: String, payload: JsonObject) {
        guard let client else { return }
        var record = payload
        record["type"] = "extension_ui_response"
        record["id"] = requestId
        // Best effort: the extension falls back on its own if this fails.
        try? client.send(record)
    }

    private func requireClient() throws -> RpcClient {
        guard let client, client.isRunning else { throw RpcError.notRunning }
        return client
    }

    private func emit(_ event: PiSessionEvent) {
        onEvent?(event)
    }
}
