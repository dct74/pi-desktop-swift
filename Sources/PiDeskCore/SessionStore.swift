import Foundation

public struct SessionSummary: Identifiable, Equatable, Sendable, Codable {
    public let id: String
    public let path: URL
    public let cwd: String
    public let title: String
    public let modified: Date
    public let size: Int64
    public let messageCount: Int
    /// True when the title came from a `session_info` entry (pi's `/name`).
    public let isNamed: Bool
    /// False when the working directory recorded in the session is gone (temporary queue
    /// runs, deleted projects). `pi` refuses to switch to such a session, so the row warns
    /// before it is clicked.
    public let cwdExists: Bool

    public init(
        id: String,
        path: URL,
        cwd: String,
        title: String,
        modified: Date,
        size: Int64,
        messageCount: Int = 0,
        isNamed: Bool = false,
        cwdExists: Bool = true
    ) {
        self.id = id
        self.path = path
        self.cwd = cwd
        self.title = title
        self.modified = modified
        self.size = size
        self.messageCount = messageCount
        self.isNamed = isNamed
        self.cwdExists = cwdExists
    }

    public var projectName: String {
        let trimmed = cwd.hasSuffix("/") ? String(cwd.dropLast()) : cwd
        let name = (trimmed as NSString).lastPathComponent
        return name.isEmpty ? cwd : name
    }
}

/// Scans `~/.pi/agent/sessions` the way `pi -r` does: every `.jsonl` file is read
/// in full, because a rename (`/name`) is appended as a `session_info` entry at
/// the end of the transcript. Results are memoised by (path, size, mtime).
/// The cache is lock-guarded and the scan only touches its own locals, so the background
/// scan and the caller can share one instance.
public final class SessionStore: @unchecked Sendable {
    private struct CacheEntry {
        let size: Int64
        let modified: Date
        let summary: SessionSummary
    }

    private let sessionsRoot: URL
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

    /// Cached listing so the sidebar is populated before the first scan finishes.
    /// The scan rewrites it afterwards, so a stale snapshot corrects itself.
    public func saveSnapshot(_ sessions: [SessionSummary], to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(sessions) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
    }

    public func loadSnapshot(from url: URL) -> [SessionSummary] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([SessionSummary].self, from: data)) ?? []
    }

    public func listSessions() -> [SessionSummary] {
        let files = sessionFiles()
        guard !files.isEmpty else { return [] }

        // Parsing is CPU-bound (byte scans + a little JSON); fan it out across
        // cores so a 100 MB history stays well under a second.
        var slots = [SessionSummary?](repeating: nil, count: files.count)
        let slotLock = NSLock()
        DispatchQueue.concurrentPerform(iterations: files.count) { index in
            guard let summary = self.summary(for: files[index]) else { return }
            slotLock.lock()
            slots[index] = summary
            slotLock.unlock()
        }

        let summaries = slots.compactMap { $0 }
        let known = Set(files.map(\.path))
        lock.lock()
        cache = cache.filter { known.contains($0.key) }
        lock.unlock()

        return summaries.sorted { $0.modified > $1.modified }
    }

    /// Mirrors `pi -r`: `sessions/<project>/*.jsonl`, one level deep. Subagent
    /// runs live several levels down (…/<uuid>/run-0/session.jsonl) and pi does
    /// not list them, so neither do we — otherwise the sidebar shows sessions the
    /// CLI never offers.
    private func sessionFiles() -> [URL] {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: sessionsRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var files: [URL] = []
        for child in children {
            let isDirectory = (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDirectory {
                let entries = (try? fm.contentsOfDirectory(
                    at: child,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )) ?? []
                files.append(contentsOf: entries.filter { $0.pathExtension.lowercased() == "jsonl" })
            } else if child.pathExtension.lowercased() == "jsonl" {
                files.append(child)
            }
        }
        return files
    }

    /// Scanning reads whole transcripts; keep it off the main thread.
    public func listSessionsInBackground() async -> [SessionSummary] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: self.listSessions())
            }
        }
    }

    func summary(for url: URL) -> SessionSummary? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        let fileModified = values?.contentModificationDate ?? Date.distantPast

        lock.lock()
        if let cached = cache[url.path], cached.size == size, cached.modified == fileModified {
            lock.unlock()
            return cached.summary
        }
        lock.unlock()

        guard let parsed = SessionFileParser.parse(url: url, size: size, fileModified: fileModified) else {
            return nil
        }

        lock.lock()
        cache[url.path] = CacheEntry(size: size, modified: fileModified, summary: parsed)
        lock.unlock()
        return parsed
    }
}

enum SessionFileParser {
    private static let chunkSize = 4 * 1024 * 1024
    private static let sessionInfoNeedle = Array("\"session_info\"".utf8)
    private static let messageNeedle = Array("\"type\":\"message\"".utf8)
    private static let userNeedle = Array("\"role\":\"user\"".utf8)
    private static let timestampNeedle = Array("\"timestamp\":\"".utf8)

    /// Streams the file in 4 MB chunks and only decodes the lines that matter:
    /// the header, `session_info` entries (renames) and the first user message.
    /// Needle lookups use `memmem` — `Data.contains(Data)` costs ~0.3 ms per line,
    /// which turned a 100 MB scan into 15 s.
    static func parse(url: URL, size: Int64, fileModified: Date) -> SessionSummary? {
        let started = Date()
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer {
            try? handle.close()
            if ProcessInfo.processInfo.environment["PIDESK_SCAN_DEBUG"] == "1" {
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                FileHandle.standardError.write(Data("[scan] \(ms)ms \(size / 1024)KB \(url.lastPathComponent)\n".utf8))
            }
        }

        var sessionId: String?
        var cwd: String?
        var name: String?
        var firstUserText: String?
        var messageCount = 0
        var lastActivity: Date?
        var headerTimestamp: Date?
        var isFirstLine = true
        var sawHeader = false
        var carry: [UInt8] = []

        func handleLine(_ linePtr: UnsafeRawPointer, _ length: Int) {
            guard length > 0 else { return }

            do {
                func decode() -> JsonObject? {
                    let data = Data(bytes: linePtr, count: length)
                    return (try? JSONSerialization.jsonObject(with: data)) as? JsonObject
                }

                if isFirstLine {
                    isFirstLine = false
                    guard let entry = decode(), (entry["type"] as? String) == "session" else { return }
                    sawHeader = true
                    sessionId = entry["id"] as? String
                    cwd = entry["cwd"] as? String
                    headerTimestamp = parseTimestamp(entry["timestamp"] as? String)
                    return
                }

                // Only a real `session_info` entry is a rename. The needle is just a
                // pre-filter: message text quotes that word all the time, and bailing out
                // here silently dropped those lines from the count, the timestamp and the
                // title search.
                if contains(linePtr, length, sessionInfoNeedle),
                   let entry = decode(), entry["type"] as? String == "session_info" {
                    let raw = (entry["name"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
                    name = raw.isEmpty ? nil : raw
                    return
                }

                guard contains(linePtr, length, messageNeedle) else { return }
                messageCount += 1

                if let stamp = lastTimestamp(linePtr, length), let date = parseTimestamp(stamp) {
                    if lastActivity == nil || date > lastActivity! {
                        lastActivity = date
                    }
                }

                if firstUserText == nil, contains(linePtr, length, userNeedle), let entry = decode(),
                   let message = entry["message"] as? JsonObject {
                    firstUserText = userText(from: message)
                }
            }
        }

        while true {
            guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else { break }
            carry.append(contentsOf: chunk)

            var lineStart = 0
            carry.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                let count = raw.count
                while lineStart < count {
                    guard let found = memchr(base.advanced(by: lineStart), 0x0A, count - lineStart) else {
                        break
                    }
                    let newline = UnsafeRawPointer(found) - base
                    handleLine(base.advanced(by: lineStart), newline - lineStart)
                    lineStart = newline + 1
                }
            }
            if lineStart > 0 {
                carry.removeFirst(lineStart)
            }
        }
        if !carry.isEmpty {
            carry.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    handleLine(base, raw.count)
                }
            }
        }

        guard sawHeader else { return nil }

        let fallbackId = url.deletingPathExtension().lastPathComponent
        let headerCwd = cwd ?? projectPath(fromDirectoryName: url.deletingLastPathComponent().lastPathComponent)
        let workingDirectory = headerCwd ?? NSHomeDirectory()

        let title: String
        if let name {
            title = name
        } else if let firstUserText, !firstUserText.isEmpty {
            title = String(firstUserText.prefix(80))
        } else {
            title = "Untitled session"
        }

        return SessionSummary(
            id: sessionId ?? fallbackId,
            path: url,
            cwd: workingDirectory,
            title: title,
            modified: lastActivity ?? headerTimestamp ?? fileModified,
            size: size,
            messageCount: messageCount,
            isNamed: name != nil,
            cwdExists: FileManager.default.fileExists(atPath: workingDirectory)
        )
    }

    // MARK: - byte helpers

    private static func contains(_ ptr: UnsafeRawPointer, _ length: Int, _ needle: [UInt8]) -> Bool {
        guard length >= needle.count else { return false }
        return needle.withUnsafeBufferPointer { pattern -> Bool in
            guard let patternBase = pattern.baseAddress else { return false }
            return memmem(ptr, length, patternBase, pattern.count) != nil
        }
    }

    private static func lastTimestamp(_ ptr: UnsafeRawPointer, _ length: Int) -> String? {
        var searchOffset = 0
        var lastMatch: Int?
        while searchOffset < length {
            let slice = ptr.advanced(by: searchOffset)
            let remaining = length - searchOffset
            let found: UnsafeMutableRawPointer? = timestampNeedle.withUnsafeBufferPointer { pattern in
                guard let patternBase = pattern.baseAddress else { return nil }
                return memmem(slice, remaining, patternBase, pattern.count)
            }
            guard let found else { break }
            let index = UnsafeRawPointer(found) - ptr
            lastMatch = index
            searchOffset = index + timestampNeedle.count
            if searchOffset >= length { break }
        }
        guard let lastMatch else { return nil }
        let valueStart = lastMatch + timestampNeedle.count
        var cursor = valueStart
        while cursor < length {
            if ptr.load(fromByteOffset: cursor, as: UInt8.self) == 0x22 { break }
            cursor += 1
        }
        guard cursor > valueStart else { return nil }
        let data = Data(bytes: ptr.advanced(by: valueStart), count: cursor - valueStart)
        return String(decoding: data, as: UTF8.self)
    }

    /// Creating an ISO8601DateFormatter costs ~0.5 ms (ICU setup), which made a
    /// 100 MB scan take seconds. Two shared instances, one per flavour.
    private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func parseTimestamp(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return fractionalFormatter.date(from: raw) ?? plainFormatter.date(from: raw)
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
    static func projectPath(fromDirectoryName name: String) -> String? {
        guard name.hasPrefix("--"), name.hasSuffix("--") else { return nil }
        let inner = String(name.dropFirst(2).dropLast(2))
        guard !inner.isEmpty else { return nil }
        return "/" + inner.replacingOccurrences(of: "-", with: "/")
    }
}
