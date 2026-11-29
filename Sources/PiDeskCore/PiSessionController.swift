import Foundation

public enum PiSessionEvent: Sendable {
    case agentStarted
    case textDelta(String)
    case thinkingDelta(String)
    case agentFinished
    case sessionChanged
    case status(String)
    case closed(String)
    case failure(String)
}

/// Owns one `pi --mode rpc` process and turns its event stream into UI-friendly
/// callbacks. Everything is delivered on `deliveryQueue` (main by default).
public final class PiSessionController {
    public private(set) var binary: PiBinary
    public private(set) var workingDirectory: URL
    public var onEvent: ((PiSessionEvent) -> Void)?

    private var client: RpcClient?
    private var streamingText = ""

    public init(binary: PiBinary, workingDirectory: URL = URL(fileURLWithPath: NSHomeDirectory())) {
        self.binary = binary
        self.workingDirectory = workingDirectory
    }

    public var isRunning: Bool { client?.isRunning ?? false }

    public func setWorkingDirectory(_ url: URL) {
        workingDirectory = url
    }

    public func start() throws {
        if let client, client.isRunning { return }

        let client = RpcClient(executable: binary.url, workingDirectory: workingDirectory)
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

    public func messages() async throws -> [ChatMessage] {
        let data = try await requireClient().request("get_messages")
        let raw = (data["messages"] as? [JsonObject]) ?? []
        return MessageParser.parse(raw)
    }

    public func switchSession(path: URL) async throws {
        streamingText = ""
        _ = try await requireClient().request("switch_session", ["sessionPath": path.path])
        emit(.sessionChanged)
    }

    public func newSession() async throws {
        streamingText = ""
        _ = try await requireClient().request("new_session")
        emit(.sessionChanged)
    }

    public func sendPrompt(_ text: String) async throws {
        streamingText = ""
        _ = try await requireClient().request("prompt", ["message": text], timeout: 120)
    }

    public func abort() async throws {
        _ = try await requireClient().request("abort")
    }

    // MARK: - Events

    private func handle(_ event: JsonObject) {
        guard let type = event["type"] as? String else { return }

        switch type {
        case "agent_start":
            streamingText = ""
            emit(.agentStarted)

        case "message_update":
            guard let payload = event["assistantMessageEvent"] as? JsonObject,
                  let kind = payload["type"] as? String
            else { return }
            switch kind {
            case "text_delta":
                if let delta = payload["delta"] as? String {
                    streamingText += delta
                    emit(.textDelta(delta))
                }
            case "thinking_delta":
                if let delta = payload["delta"] as? String {
                    emit(.thinkingDelta(delta))
                }
            default:
                break
            }

        case "message_end":
            streamingText = ""

        case "agent_end":
            emit(.agentFinished)

        case "extension_ui_request":
            handleExtensionUI(event)

        case "error":
            let message = (event["errorMessage"] as? String) ?? (event["message"] as? String) ?? "pi reported an error"
            emit(.failure(message))

        default:
            break
        }
    }

    /// Minimal integration for M1: acknowledge notifications and reject the rest
    /// so extensions never hang waiting for a UI that does not exist yet.
    private func handleExtensionUI(_ event: JsonObject) {
        guard let method = event["method"] as? String,
              let requestId = event["id"] as? String
        else { return }

        switch method {
        case "notify":
            if let message = event["message"] as? String, !message.isEmpty {
                emit(.status(message))
            }
            respondExtensionUI(requestId: requestId, payload: ["success": true])
        default:
            respondExtensionUI(
                requestId: requestId,
                payload: [
                    "success": false,
                    "error": "Unsupported extension UI capability: \(method)",
                ]
            )
        }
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
