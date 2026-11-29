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
