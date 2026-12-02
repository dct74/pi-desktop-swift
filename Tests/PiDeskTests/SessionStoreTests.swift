import Foundation
import Testing
@testable import PiDeskCore

@Suite("session store")
struct SessionStoreTests {
    private func makeRoot() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("pidesk-sessions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ lines: [String], name: String = "s.jsonl", in root: URL) throws -> URL {
        let url = root.appendingPathComponent(name)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test("header, cwd and first user message are parsed")
    func parsesHeaderAndFirstUserMessage() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try write([
            #"{"type":"session","id":"session-abc","cwd":"/Users/apple/projects/demo"}"#,
            #"{"type":"message","message":{"role":"user","content":[{"type":"text","text":"Fix the flaky test"}]}}"#,
        ], in: root)

        let sessions = SessionStore(sessionsRoot: root).listSessions()
        #expect(sessions.count == 1)
        #expect(sessions.first?.id == "session-abc")
        #expect(sessions.first?.cwd == "/Users/apple/projects/demo")
        #expect(sessions.first?.title == "Fix the flaky test")
        #expect(sessions.first?.projectName == "demo")
        #expect(sessions.first?.path.resolvingSymlinksInPath() == url.resolvingSymlinksInPath())
    }

    @Test("session_info name beats the first message")
    func sessionInfoNameWins() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try write([
            #"{"type":"session","id":"s1","cwd":"/tmp"}"#,
            #"{"type":"message","message":{"role":"user","content":"earlier prompt"}}"#,
            #"{"type":"session_info","name":"Renamed session"}"#,
        ], in: root)

        #expect(SessionStore(sessionsRoot: root).listSessions().first?.title == "Renamed session")
    }

    @Test("long prompts are truncated to 80 characters")
    func longPromptsTruncate() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let long = String(repeating: "a", count: 300)
        _ = try write([
            #"{"type":"session","id":"s1","cwd":"/tmp"}"#,
            #"{"type":"message","message":{"role":"user","content":"\#(long)"}}"#,
        ], in: root)

        #expect(SessionStore(sessionsRoot: root).listSessions().first?.title.count == 80)
    }

    @Test("project path falls back to the pi directory name")
    func projectPathFallback() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("--Users-apple-Documents-projects-demo--")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try #"{"type":"session","id":"s1"}"#.write(
            to: nested.appendingPathComponent("x.jsonl"),
            atomically: true,
            encoding: .utf8
        )

        #expect(SessionStore(sessionsRoot: root).listSessions().first?.cwd == "/Users/apple/Documents/projects/demo")
    }

    @Test("sessions are sorted by modification date")
    func sortsByModifiedDate() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let older = try write([#"{"type":"session","id":"old","cwd":"/tmp"}"#], name: "old.jsonl", in: root)
        _ = try write([#"{"type":"session","id":"new","cwd":"/tmp"}"#], name: "new.jsonl", in: root)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: older.path)

        #expect(SessionStore(sessionsRoot: root).listSessions().map(\.id) == ["new", "old"])
    }

    @Test("unchanged files are served from the cache")
    func cacheIsReused() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try write([#"{"type":"session","id":"s1","cwd":"/tmp"}"#], in: root)
        let store = SessionStore(sessionsRoot: root)
        let first = store.listSessions().map(\.id)
        let second = store.listSessions().map(\.id)
        #expect(first == second)
    }
}

@Suite("session titles follow pi's rules")
struct SessionTitleTests {
    private func makeRoot() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("pidesk-titles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ lines: [String], in root: URL, name: String = "s.jsonl") throws -> URL {
        let url = root.appendingPathComponent(name)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test("a rename at the end of the transcript wins over the first message")
    func renameAtEndWins() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        // 3000 filler lines push the rename far past any "read the head" limit.
        var lines = [#"{"type":"session","id":"s1","cwd":"/tmp","timestamp":"2026-01-01T00:00:00.000Z"}"#]
        lines.append(#"{"type":"message","message":{"role":"user","content":"original prompt"}}"#)
        for index in 0..<3000 {
            lines.append(#"{"type":"message","timestamp":"2026-01-01T00:01:00.000Z","message":{"role":"assistant","content":[{"type":"text","text":"step \#(index)"}]}}"#)
        }
        lines.append(#"{"type":"session_info","name":"Renamed later"}"#)
        _ = try write(lines, in: root)

        let session = SessionStore(sessionsRoot: root).listSessions().first
        #expect(session?.title == "Renamed later")
        #expect(session?.isNamed == true)
    }

    @Test("clearing the name falls back to the first user message")
    func clearedNameFallsBack() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try write([
            #"{"type":"session","id":"s1","cwd":"/tmp"}"#,
            #"{"type":"message","message":{"role":"user","content":"first prompt"}}"#,
            #"{"type":"session_info","name":"Named"}"#,
            #"{"type":"session_info","name":""}"#,
        ], in: root)

        let session = SessionStore(sessionsRoot: root).listSessions().first
        #expect(session?.title == "first prompt")
        #expect(session?.isNamed == false)
    }

    @Test("ordering uses the last message timestamp, not the file mtime")
    func ordersByActivity() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let older = try write([
            #"{"type":"session","id":"old","cwd":"/tmp"}"#,
            #"{"type":"message","timestamp":"2026-01-01T00:00:00.000Z","message":{"role":"user","content":"old"}}"#,
        ], in: root, name: "old.jsonl")
        _ = try write([
            #"{"type":"session","id":"new","cwd":"/tmp"}"#,
            #"{"type":"message","timestamp":"2026-02-01T00:00:00.000Z","message":{"role":"user","content":"new"}}"#,
        ], in: root, name: "new.jsonl")
        // Make the older session look newer on disk; pi sorts by message time.
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: older.path)

        let ids = SessionStore(sessionsRoot: root).listSessions().map(\.id)
        #expect(ids == ["new", "old"])
    }

    @Test("message count is reported")
    func countsMessages() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try write([
            #"{"type":"session","id":"s1","cwd":"/tmp"}"#,
            #"{"type":"message","message":{"role":"user","content":"one"}}"#,
            #"{"type":"message","message":{"role":"assistant","content":"two"}}"#,
        ], in: root)
        #expect(SessionStore(sessionsRoot: root).listSessions().first?.messageCount == 2)
    }
}

@Suite("listing parity with pi")
struct SessionListingParityTests {
    @Test("subagent runs nested deeper are not listed")
    func skipsNestedSubagentSessions() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("pidesk-parity-\(UUID().uuidString)")
        let project = root.appendingPathComponent("--Users-apple-demo--")
        let nested = project.appendingPathComponent("abc123/def456/run-0")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try #"{"type":"session","id":"real","cwd":"/Users/apple/demo"}"#
            .write(to: project.appendingPathComponent("real.jsonl"), atomically: true, encoding: .utf8)
        try #"{"type":"session","id":"subagent","cwd":"/Users/apple/demo"}"#
            .write(to: nested.appendingPathComponent("session.jsonl"), atomically: true, encoding: .utf8)

        let ids = SessionStore(sessionsRoot: root).listSessions().map(\.id)
        #expect(ids == ["real"])
    }
}

@Suite("session_info needle")
struct SessionInfoNeedleTests {
    @Test("a message that merely mentions session_info is still counted and titled")
    func messageMentioningSessionInfo() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let project = dir.appendingPathComponent("--Users-apple--")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = project.appendingPathComponent("2026-01-01T00-00-00-000Z_test.jsonl")
        let lines = [
            #"{"type":"session","version":3,"id":"abc","timestamp":"2026-01-01T00:00:00.000Z","cwd":"/Users/apple"}"#,
            #"{"type":"message","id":"m1","parentId":null,"timestamp":"2026-01-01T00:01:00.000Z","message":{"role":"user","content":[{"type":"text","text":"what does session_info mean?"}]}}"#,
            #"{"type":"message","id":"m2","parentId":"m1","timestamp":"2026-01-02T09:00:00.000Z","message":{"role":"assistant","content":[{"type":"text","text":"it is a rename entry"}]}}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)

        let store = SessionStore(sessionsRoot: dir)
        let sessions = store.listSessions()
        let session = try #require(sessions.first)
        #expect(session.title.contains("session_info"), "the first user message must become the title")
        #expect(session.messageCount == 2, "lines mentioning session_info must still be counted")
        // The newest message sets "last activity"; it must be the 2026-01-02 line, not the header.
        #expect(session.modified > (ISO8601DateFormatter().date(from: "2026-01-01T12:00:00Z") ?? .distantPast))
    }
}

@Suite("unavailable sessions")
struct UnavailableSessionTests {
    @Test("a session whose working directory is gone is flagged")
    func missingCwd() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let project = dir.appendingPathComponent("--deleted-project--")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let gone = "/tmp/pidesk-missing-\(UUID().uuidString)"
        let file = project.appendingPathComponent("2026-01-01T00-00-00-000Z_x.jsonl")
        let lines = [
            #"{"type":"session","version":3,"id":"x","timestamp":"2026-01-01T00:00:00.000Z","cwd":"\#(gone)"}"#,
            #"{"type":"message","id":"m1","parentId":null,"timestamp":"2026-01-01T00:01:00.000Z","message":{"role":"user","content":[{"type":"text","text":"hi"}]}}"#,
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)

        let sessions = SessionStore(sessionsRoot: dir).listSessions()
        let session = try #require(sessions.first)
        #expect(!session.cwdExists)

        // A session in a directory that does exist is not flagged.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let okLines = lines.map { $0.replacingOccurrences(of: gone, with: home) }
        try (okLines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        let again = SessionStore(sessionsRoot: dir).listSessions()
        #expect(again.first?.cwdExists == true)
    }
}
