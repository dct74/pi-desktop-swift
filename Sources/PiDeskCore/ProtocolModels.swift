import Foundation

public struct ModelOption: Identifiable, Sendable, Equatable {
    public let provider: String
    public let id: String
    public let name: String
    public let hasReasoning: Bool
    public let contextWindow: Int?

    public var stableId: String { "\(provider)/\(id)" }

    public init(provider: String, id: String, name: String, hasReasoning: Bool = false, contextWindow: Int? = nil) {
        self.provider = provider
        self.id = id
        self.name = name
        self.hasReasoning = hasReasoning
        self.contextWindow = contextWindow
    }
}

public struct SessionTreeRow: Identifiable, Sendable, Equatable {
    public let id: String
    public let depth: Int
    public let label: String
    public let isLeaf: Bool

    public init(id: String, depth: Int, label: String, isLeaf: Bool) {
        self.id = id
        self.depth = depth
        self.label = label
        self.isLeaf = isLeaf
    }
}

public struct ForkOption: Identifiable, Sendable, Equatable {
    public let id: String
    public let text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

public struct QueueSnapshot: Sendable, Equatable {
    public var steering: [String]
    public var followUp: [String]

    public var total: Int { steering.count + followUp.count }

    public init(steering: [String] = [], followUp: [String] = []) {
        self.steering = steering
        self.followUp = followUp
    }
}

public enum StreamingBehavior: String, Sendable {
    case steer
    case followUp
}

/// Pure translations from RPC payloads to UI models — kept here so they are
/// unit tested without a running pi.
/// Token/cost accounting for the current session, from `get_session_stats`.
public struct SessionStats: Equatable, Sendable {
    public let input: Int
    public let output: Int
    public let cacheRead: Int
    public let cacheWrite: Int
    /// pi's own USD estimate; only used for non-DeepSeek models.
    public let cost: Double
    public let contextTokens: Int
    public let contextWindow: Int
    /// nil after a compaction, until the next response.
    public let contextPercent: Double?

    public var promptTokens: Int { input + cacheRead + cacheWrite }

    /// Cache hit rate over everything this session sent as input.
    public var cacheHitRate: Double? {
        guard promptTokens > 0, cacheRead > 0 else { return nil }
        return Double(cacheRead) / Double(promptTokens)
    }
}

public enum ProtocolParsers {
    public static func models(from data: JsonObject) -> [ModelOption] {
        let raw = (data["models"] as? [JsonObject]) ?? []
        return raw.compactMap { entry in
            guard let id = entry["id"] as? String, !id.isEmpty else { return nil }
            return ModelOption(
                provider: (entry["provider"] as? String) ?? "unknown",
                id: id,
                name: (entry["name"] as? String) ?? id,
                hasReasoning: (entry["reasoning"] as? Bool) ?? false,
                contextWindow: entry["contextWindow"] as? Int
            )
        }
        .sorted { ($0.provider, $0.name) < ($1.provider, $1.name) }
    }

    public static func sessionStats(from data: JsonObject) -> SessionStats {
        let tokens = (data["tokens"] as? JsonObject) ?? [:]
        let usage = (data["contextUsage"] as? JsonObject) ?? [:]
        func int(_ object: JsonObject, _ key: String) -> Int {
            if let value = object[key] as? Int { return value }
            if let value = object[key] as? Double { return Int(value) }
            return 0
        }
        return SessionStats(
            input: int(tokens, "input"),
            output: int(tokens, "output"),
            cacheRead: int(tokens, "cacheRead"),
            cacheWrite: int(tokens, "cacheWrite"),
            cost: (data["cost"] as? Double) ?? 0,
            contextTokens: int(usage, "tokens"),
            contextWindow: int(usage, "contextWindow"),
            contextPercent: (usage["percent"] as? Double)
        )
    }

    public static func thinkingLevels(from data: JsonObject) -> [String] {
        let raw = (data["levels"] as? [Any]) ?? []
        return raw.compactMap { $0 as? String }
    }

    public static func queue(from data: JsonObject) -> QueueSnapshot {
        QueueSnapshot(
            steering: stringArray(data["steering"]),
            followUp: stringArray(data["followUp"])
        )
    }

    public static func forkOptions(from data: JsonObject) -> [ForkOption] {
        let raw = (data["messages"] as? [JsonObject]) ?? []
        return raw.compactMap { entry in
            guard let entryId = entry["entryId"] as? String, !entryId.isEmpty else { return nil }
            let text = (entry["text"] as? String) ?? ""
            return ForkOption(id: entryId, text: text.replacingOccurrences(of: "\n", with: " "))
        }
    }

    static func label(for entry: JsonObject) -> String {
        let type = (entry["type"] as? String) ?? "entry"
        switch type {
        case "message":
            guard let message = entry["message"] as? JsonObject else { return "message" }
            let role = (message["role"] as? String) ?? "?"
            let text = textPreview(message)
            return text.isEmpty ? role : "\(role): \(text)"
        case "model_change":
            let provider = (entry["provider"] as? String) ?? "?"
            let model = (entry["modelId"] as? String) ?? "?"
            return "model → \(provider)/\(model)"
        case "thinking_level_change":
            return "thinking → \((entry["thinkingLevel"] as? String) ?? "?")"
        case "session_info":
            return "name → \((entry["name"] as? String) ?? "cleared")"
        case "compaction":
            return "compaction"
        default:
            return type.replacingOccurrences(of: "_", with: " ")
        }
    }

    static func textPreview(_ message: JsonObject) -> String {
        switch message["content"] {
        case let string as String:
            return String(string.replacingOccurrences(of: "\n", with: " ").prefix(70))
        case let blocks as [JsonObject]:
            let text = blocks.compactMap { block -> String? in
                guard (block["type"] as? String) == "text" else { return nil }
                return block["text"] as? String
            }.joined(separator: " ")
            return String(text.replacingOccurrences(of: "\n", with: " ").prefix(70))
        default:
            return ""
        }
    }

    static func stringArray(_ value: Any?) -> [String] {
        guard let array = value as? [Any] else { return [] }
        return array.compactMap { item in
            if let string = item as? String { return string }
            if let object = item as? JsonObject, let text = object["message"] as? String { return text }
            if let object = item as? JsonObject, let text = object["text"] as? String { return text }
            return nil
        }
    }
}

public enum SessionTreeBuilder {
    public static func rows(from data: JsonObject) -> [SessionTreeRow] {
        let entries = (data["entries"] as? [JsonObject]) ?? []
        let leafId = data["leafId"] as? String
        return rows(entries: entries, leafId: leafId)
    }

    public static func rows(entries: [JsonObject], leafId: String?) -> [SessionTreeRow] {
        var labelsByTarget: [String: String] = [:]
        for entry in entries where (entry["type"] as? String) == "label" {
            guard let target = entry["targetId"] as? String, !target.isEmpty else { continue }
            let label = (entry["label"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            if label.isEmpty {
                labelsByTarget.removeValue(forKey: target)
            } else {
                labelsByTarget[target] = label
            }
        }

        var order: [String] = []
        var parents: [String: String] = [:]
        var labels: [String: String] = [:]

        for entry in entries {
            guard let type = entry["type"] as? String, type != "session", type != "label" else { continue }
            guard let id = entry["id"] as? String, !id.isEmpty else { continue }
            order.append(id)
            if let parent = entry["parentId"] as? String, !parent.isEmpty {
                parents[id] = parent
            }
            let base = ProtocolParsers.label(for: entry)
            labels[id] = labelsByTarget[id].map { "\($0) · \(base)" } ?? base
        }

        var childrenByParent: [String: [String]] = [:]
        var roots: [String] = []
        for id in order {
            if let parent = parents[id], labels[parent] != nil {
                childrenByParent[parent, default: []].append(id)
            } else {
                roots.append(id)
            }
        }

        // Explicit stack: a linear session is one chain thousands of entries long.
        var rows: [SessionTreeRow] = []
        var stack: [(id: String, depth: Int)] = roots.reversed().map { ($0, 0) }
        while let next = stack.popLast() {
            rows.append(
                SessionTreeRow(
                    id: next.id,
                    depth: next.depth,
                    label: labels[next.id] ?? next.id,
                    isLeaf: next.id == leafId
                )
            )
            for child in (childrenByParent[next.id] ?? []).reversed() {
                stack.append((child, next.depth + 1))
            }
        }
        return rows
    }
}
