import Foundation

public struct ToolCallEntry: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let arguments: String
    public var result: String?
    public var isError: Bool

    public init(id: String, name: String, arguments: String, result: String? = nil, isError: Bool = false) {
        self.id = id
        self.name = name
        self.arguments = arguments
        self.result = result
        self.isError = isError
    }

    /// One-line argument preview: the interesting part of a tool call without
    /// dumping the whole JSON blob into the timeline.
    public var argumentPreview: String {
        guard let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? JsonObject
        else {
            return arguments.replacingOccurrences(of: "\n", with: " ")
        }
        for key in ["command", "path", "file_path", "query", "url", "pattern"] {
            if let value = object[key] as? String, !value.isEmpty {
                return value.replacingOccurrences(of: "\n", with: " ")
            }
        }
        return arguments.replacingOccurrences(of: "\n", with: " ")
    }
}

/// Consecutive tool calls from one assistant run, folded into a single card.
public struct ToolWorkflow: Identifiable, Sendable, Equatable {
    public let id: String
    public var calls: [ToolCallEntry]
    public var finalText: String
    public var isError: Bool

    public init(id: String, calls: [ToolCallEntry], finalText: String = "", isError: Bool = false) {
        self.id = id
        self.calls = calls
        self.finalText = finalText
        self.isError = isError
    }

    public var summary: String {
        let names = Set(calls.map(\.name))
        if names.count == 1, let name = names.first {
            return calls.count == 1 ? name : "\(calls.count)× \(name)"
        }
        return "\(calls.count) tool calls"
    }
}

public enum TimelineRow: Identifiable, Sendable, Equatable {
    case message(ChatMessage)
    case workflow(ToolWorkflow)

    public var id: String {
        switch self {
        case let .message(message): return "msg-\(message.id)"
        case let .workflow(workflow): return "wf-\(workflow.id)"
        }
    }
}

/// Folds a flat transcript into timeline rows: assistant tool runs become one
/// workflow card with their results attached, everything else stays a message.
public enum TimelineBuilder {
    public static func build(_ messages: [ChatMessage]) -> [TimelineRow] {
        var rows: [TimelineRow] = []
        var workflow: ToolWorkflow?
        var workflowIndex: Int?

        func flushWorkflow() {
            // Rows are inserted as the run grows; only append when it never was.
            if let workflow, workflowIndex == nil {
                rows.append(.workflow(workflow))
            }
            workflow = nil
            workflowIndex = nil
        }

        for message in messages {
            switch message.role {
            case .assistant:
                if !message.toolCalls.isEmpty {
                    var current = workflow ?? ToolWorkflow(id: firstCallId(message), calls: [])
                    current.calls.append(contentsOf: message.toolCalls.map {
                        ToolCallEntry(id: $0.id, name: $0.name, arguments: $0.arguments)
                    })
                    if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        current.finalText = message.text
                    } else if !message.thinking.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              current.finalText.isEmpty {
                        // Keep the card readable: thinking of the last step wins.
                        current.finalText = ""
                    }
                    workflow = current
                    if let index = workflowIndex {
                        rows[index] = .workflow(current)
                    } else {
                        workflowIndex = rows.count
                        rows.append(.workflow(current))
                    }
                    continue
                }

                if var current = workflow {
                    // Assistant wrapped up the run with plain text.
                    if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        current.finalText = message.text
                        workflow = current
                        if let index = workflowIndex {
                            rows[index] = .workflow(current)
                        }
                        flushWorkflow()
                        continue
                    }
                }
                flushWorkflow()
                rows.append(.message(message))

            case .toolResult:
                if var current = workflow, let index = workflowIndex,
                   let callIndex = current.calls.firstIndex(where: { $0.id == message.toolCallId }) {
                    current.calls[callIndex].result = message.text
                    current.calls[callIndex].isError = message.isError
                    if message.isError {
                        current.isError = true
                    }
                    workflow = current
                    rows[index] = .workflow(current)
                    continue
                }
                // Orphan result (session loaded mid-run): show it on its own.
                flushWorkflow()
                rows.append(.message(message))

            default:
                flushWorkflow()
                rows.append(.message(message))
            }
        }

        flushWorkflow()
        return rows
    }

    private static func firstCallId(_ message: ChatMessage) -> String {
        message.toolCalls.first?.id ?? message.id
    }
}
