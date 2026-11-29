import Foundation

public struct ToolCallSummary: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let arguments: String

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

public struct ChatMessage: Identifiable, Sendable, Equatable {
    public enum Role: String, Sendable {
        case user
        case assistant
        case system
        case toolResult
        case custom
    }

    public let id: String
    public let role: Role
    public let text: String
    public let thinking: String
    public let toolCalls: [ToolCallSummary]
    public let toolName: String?
    /// Present on `toolResult` messages: links the result back to its call.
    public let toolCallId: String?
    public let isError: Bool

    public init(
        id: String,
        role: Role,
        text: String = "",
        thinking: String = "",
        toolCalls: [ToolCallSummary] = [],
        toolName: String? = nil,
        toolCallId: String? = nil,
        isError: Bool = false
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.thinking = thinking
        self.toolCalls = toolCalls
        self.toolName = toolName
        self.toolCallId = toolCallId
        self.isError = isError
    }
}

/// Turns the `get_messages` payload into rows the UI can render.
public enum MessageParser {
    public static func parse(_ raw: [JsonObject]) -> [ChatMessage] {
        raw.enumerated().compactMap { index, entry in
            parseOne(entry, index: index)
        }
    }

    static func parseOne(_ entry: JsonObject, index: Int) -> ChatMessage? {
        let roleRaw = (entry["role"] as? String) ?? ""
        guard let role = ChatMessage.Role(rawValue: roleRaw) else { return nil }

        let id = (entry["id"] as? String)
            ?? (entry["timestamp"] as? String)
            ?? "msg-\(index)"

        var text = ""
        var thinking = ""
        var toolCalls: [ToolCallSummary] = []

        switch entry["content"] {
        case let string as String:
            text = string
        case let blocks as [JsonObject]:
            for block in blocks {
                switch block["type"] as? String {
                case "text":
                    text += (block["text"] as? String) ?? ""
                case "thinking":
                    thinking += (block["thinking"] as? String) ?? (block["text"] as? String) ?? ""
                case "toolCall":
                    let name = (block["name"] as? String) ?? "tool"
                    let callId = (block["id"] as? String) ?? "\(id)-\(name)"
                    toolCalls.append(
                        ToolCallSummary(id: callId, name: name, arguments: compactJson(block["arguments"]))
                    )
                default:
                    break
                }
            }
        default:
            if let nested = entry["content"] as? JsonObject, let inner = nested["text"] as? String {
                text = inner
            }
        }

        let toolName = entry["toolName"] as? String
        let toolCallId = entry["toolCallId"] as? String
        let isError = (entry["isError"] as? Bool) ?? false

        if role == .toolResult && text.isEmpty {
            text = compactJson(entry["content"])
        }
        if role == .toolResult && text.isEmpty {
            text = compactJson(entry["result"])
        }

        return ChatMessage(
            id: id,
            role: role,
            text: text,
            thinking: thinking,
            toolCalls: toolCalls,
            toolName: toolName,
            toolCallId: toolCallId,
            isError: isError
        )
    }

    static func compactJson(_ value: Any?) -> String {
        guard let value else { return "" }
        if let string = value as? String { return string }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]),
              let json = String(data: data, encoding: .utf8)
        else {
            return String(describing: value)
        }
        return json
    }
}
