import Foundation

public struct SessionSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let path: URL
    public let cwd: String
    public let title: String
    public let modified: Date
    public let size: Int64

    public init(id: String, path: URL, cwd: String, title: String, modified: Date, size: Int64) {
        self.id = id
        self.path = path
        self.cwd = cwd
        self.title = title
        self.modified = modified
        self.size = size
    }

    public var projectName: String {
        let trimmed = cwd.hasSuffix("/") ? String(cwd.dropLast()) : cwd
        let name = (trimmed as NSString).lastPathComponent
        return name.isEmpty ? cwd : name
    }
}

/// Scans `~/.pi/agent/sessions` for session files.
///
/// Only the first chunk of each file is parsed (header + title) and results are
/// memoised by (path, size, mtime), so listing stays instant on a directory with
/// hundreds of megabytes of history.
public final class SessionStore {
    private struct CacheEntry {
        let size: Int64
        let modified: Date
        let summary: SessionSummary
    }

    private let sessionsRoot: URL
    private let headerReadLimit = 256 * 1024
    private var cache: [String: CacheEntry] = [:]
    private let lock = NSLock()

    public init(sessionsRoot: URL? = nil, env: [String: String] = ProcessInfo.processInfo.environment) {
        if let sessionsRoot {
            self.sessionsRoot = sessionsRoot
            return
        }
        let agentDir: String
        if let override = env["PI_CODING_AGENT_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            agentDir = (override as NSString).expandingTildeInPath
        } else {
            let home = env["HOME"] ?? NSHomeDirectory()
            agentDir = "\(home)/.pi/agent"
        }
        self.sessionsRoot = URL(fileURLWithPath: agentDir).appendingPathComponent("sessions")
    }

    public var root: URL { sessionsRoot }

    public func listSessions() -> [SessionSummary] {
        guard let enumerator = FileManager.default.enumerator(
            at: sessionsRoot,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var summaries: [SessionSummary] = []
        var seenPaths = Set<String>()

        for case let url as URL in enumerator where url.pathExtension.lowercased() == "jsonl" {
            seenPaths.insert(url.path)
            if let summary = summary(for: url) {
                summaries.append(summary)
            }
        }

        lock.lock()
        cache = cache.filter { seenPaths.contains($0.key) }
        lock.unlock()

        return summaries.sorted { $0.modified > $1.modified }
    }

    func summary(for url: URL) -> SessionSummary? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        let modified = values?.contentModificationDate ?? Date.distantPast

        lock.lock()
        if let cached = cache[url.path], cached.size == size, cached.modified == modified {
            lock.unlock()
            return cached.summary
        }
        lock.unlock()

        guard let parsed = SessionFileParser.parse(url: url, limit: headerReadLimit, size: size, modified: modified) else {
            return nil
        }

        lock.lock()
        cache[url.path] = CacheEntry(size: size, modified: modified, summary: parsed)
        lock.unlock()
        return parsed
    }
}

enum SessionFileParser {
    static func parse(url: URL, limit: Int, size: Int64, modified: Date) -> SessionSummary? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let data = (try? handle.read(upToCount: limit)) ?? Data()
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return nil }

        var sessionId: String?
        var cwd: String?
        var name: String?
        var firstUserText: String?

        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let lineData = line.data(using: .utf8),
                  let entry = try? JSONSerialization.jsonObject(with: lineData) as? JsonObject,
                  let type = entry["type"] as? String
            else {
                continue
            }

            switch type {
            case "session":
                sessionId = entry["id"] as? String
                cwd = entry["cwd"] as? String
            case "session_info":
                if let raw = entry["name"] as? String, !raw.trimmingCharacters(in: .whitespaces).isEmpty {
                    name = raw.trimmingCharacters(in: .whitespaces)
                }
            case "message":
                guard firstUserText == nil,
                      let message = entry["message"] as? JsonObject,
                      (message["role"] as? String) == "user"
                else { continue }
                firstUserText = userText(from: message)
            default:
                continue
            }
        }

        let fallbackId = url.deletingPathExtension().lastPathComponent
        let id = sessionId ?? fallbackId
        let workingDirectory = cwd ?? Self.projectPathFromDirectoryName(url.deletingLastPathComponent().lastPathComponent)
            ?? NSHomeDirectory()

        let title: String
        if let name, !name.isEmpty {
            title = name
        } else if let firstUserText, !firstUserText.isEmpty {
            title = String(firstUserText.prefix(80))
        } else {
            title = "Untitled session"
        }

        return SessionSummary(
            id: id,
            path: url,
            cwd: workingDirectory,
            title: title,
            modified: modified,
            size: size
        )
    }

    static func userText(from message: JsonObject) -> String {
        switch message["content"] {
        case let string as String:
            return string.trimmingCharacters(in: .whitespacesAndNewlines)
        case let blocks as [JsonObject]:
            let text = blocks.compactMap { block -> String? in
                guard (block["type"] as? String) == "text" else { return nil }
                return block["text"] as? String
            }.joined(separator: " ")
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        default:
            return ""
        }
    }

    /// pi stores sessions under `--Users-apple-Documents-project--`, which lets
    /// the sidebar show a project even when the header is unreadable.
    static func projectPathFromDirectoryName(_ name: String) -> String? {
        guard name.hasPrefix("--"), name.hasSuffix("--") else { return nil }
        let inner = String(name.dropFirst(2).dropLast(2))
        guard !inner.isEmpty else { return nil }
        return "/" + inner.replacingOccurrences(of: "-", with: "/")
    }
}
