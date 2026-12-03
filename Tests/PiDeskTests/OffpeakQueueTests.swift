import Foundation
import Testing
@testable import PiDeskCore

@Suite("offpeak queue")
struct OffpeakQueueTests {
    private func makeRoot() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("pidesk-offpeak-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// One queue entry the way the skill writes it: `task.md` plus `state`.
    @discardableResult
    private func addTask(
        _ root: URL,
        id: String,
        instruction: String = "查一下某件事",
        state: String = "pending",
        journal: String? = nil,
        journalDate: Date? = nil,
        stateDate: Date? = nil,
        workerPID: Int32? = nil
    ) throws -> URL {
        let directory = root.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try instruction.write(
            to: directory.appendingPathComponent("task.md"), atomically: true, encoding: .utf8
        )
        let stateURL = directory.appendingPathComponent("state")
        try state.write(to: stateURL, atomically: true, encoding: .utf8)
        if let stateDate {
            try FileManager.default.setAttributes([.modificationDate: stateDate], ofItemAtPath: stateURL.path)
        }
        if let journal {
            let url = directory.appendingPathComponent("journal.md")
            try journal.write(to: url, atomically: true, encoding: .utf8)
            if let journalDate {
                try FileManager.default.setAttributes([.modificationDate: journalDate], ofItemAtPath: url.path)
            }
        }
        if let workerPID {
            try "\(workerPID)\n".write(
                to: directory.appendingPathComponent("worker.pid"), atomically: true, encoding: .utf8
            )
        }
        return directory
    }

    @Test("state marker decides queued, running and done")
    func stateFromDisk() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try addTask(root, id: "1203-090000")
        try addTask(root, id: "1203-091000", workerPID: 4242)
        try addTask(root, id: "1203-092000", state: "done", journal: "- [x] done\n")

        let tasks = OffpeakQueue.load(root: root, isRunning: { _ in true })
        let byId = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.state) })
        #expect(byId["1203-090000"] == .pending)
        #expect(byId["1203-091000"] == .running)
        #expect(byId["1203-092000"] == .done)
    }

    @Test("a stale worker pid file does not read as running")
    func deadWorkerIsQueued() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try addTask(root, id: "1203-090000", workerPID: 4242)

        // Whatever the pid was, the process group is gone: the task is back in the queue.
        let tasks = OffpeakQueue.load(root: root, isRunning: { _ in false })
        #expect(tasks.first?.state == .pending)
    }

    @Test("a done task is done even if a worker pid is left behind")
    func doneBeatsWorkerPID() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try addTask(root, id: "1203-090000", state: "done", journal: "done\n", workerPID: 4242)

        let tasks = OffpeakQueue.load(root: root, isRunning: { _ in true })
        #expect(tasks.first?.state == .done)
    }

    @Test("rows list what needs attention first")
    func ordering() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_000_500)
        try addTask(root, id: "done-old", state: "done", journal: "x\n", journalDate: older)
        try addTask(root, id: "queued-new", journal: "x\n", journalDate: newer)
        try addTask(root, id: "running", journal: "x\n", journalDate: older, workerPID: 4242)
        try addTask(root, id: "done-new", state: "done", journal: "x\n", journalDate: newer)

        let order = OffpeakQueue.load(root: root, isRunning: { _ in true }).map(\.id)
        #expect(order == ["running", "queued-new", "done-new", "done-old"])
    }

    @Test("the title is the first line of task.md, truncated to one row")
    func titleExtraction() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let long = String(repeating: "很长的任务说明", count: 40)
        try addTask(root, id: "a", instruction: "\n# 修一下截图阴影\n第二行不参与\n")
        try addTask(root, id: "b", instruction: long)
        try addTask(root, id: "c", instruction: "")

        let byId = Dictionary(uniqueKeysWithValues: OffpeakQueue.load(root: root).map { ($0.id, $0.title) })
        #expect(byId["a"] == "修一下截图阴影")
        #expect(byId["b"]?.count == OffpeakQueue.titleLimit)
        // Nothing to show: the id is still better than an empty row.
        #expect(byId["c"] == "c")
    }

    @Test("progress time is the newer of journal.md and state")
    func updatedFromFiles() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let directory = try addTask(root, id: "a", journal: "x\n", journalDate: stamp)
        let stateURL = directory.appendingPathComponent("state")
        let later = Date(timeIntervalSince1970: 1_700_000_900)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: stateURL.path)

        let task = try #require(OffpeakQueue.load(root: root).first)
        #expect(abs(task.updated.timeIntervalSince(later)) < 1)
        #expect(task.hasJournal)
    }

    @Test("a finished task leaves the section once it was opened")
    func seenDoneTaskIsHidden() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let finished = Date(timeIntervalSince1970: 1_700_000_000)
        try addTask(
            root, id: "a", state: "done", journal: "done\n", journalDate: finished, stateDate: finished
        )

        let tasks = OffpeakQueue.load(root: root)
        #expect(OffpeakQueue.visible(tasks, seen: [:]).count == 1)
        #expect(OffpeakQueue.visible(tasks, seen: ["a": finished.addingTimeInterval(60)]).isEmpty)
    }

    @Test("a queued task stays in the section even after it was opened")
    func seenPendingTaskStays() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try addTask(root, id: "a", journal: "- [ ] 还没做完\n", journalDate: Date(timeIntervalSince1970: 1_700_000_000))

        let tasks = OffpeakQueue.load(root: root)
        let seen = ["a": Date(timeIntervalSinceNow: 60)]
        #expect(OffpeakQueue.visible(tasks, seen: seen).map(\.id) == ["a"])
    }

    @Test("a task that finished after it was opened shows up again")
    func taskSeenBeforeFinishingComesBack() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let journalDate = Date(timeIntervalSince1970: 1_700_000_000)
        try addTask(
            root, id: "a", state: "done", journal: "done\n", journalDate: journalDate, stateDate: journalDate
        )

        let tasks = OffpeakQueue.load(root: root)
        let openedWhileRunning = ["a": journalDate.addingTimeInterval(-300)]
        #expect(OffpeakQueue.visible(tasks, seen: openedWhileRunning).map(\.id) == ["a"])
    }

    @Test("dismissal times survive a save and load")
    func seenRoundTrip() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Application Support/offpeak-seen.json")
        let stamp = Date(timeIntervalSince1970: 1_700_000_000.456)

        OffpeakSeenStore.save(["1203-090000": stamp], to: url)
        let loaded = OffpeakSeenStore.load(from: url)
        #expect(abs((loaded["1203-090000"] ?? .distantPast).timeIntervalSince(stamp)) < 0.001)
        // A missing file is an empty map, not a failure.
        #expect(OffpeakSeenStore.load(from: root.appendingPathComponent("nope.json")).isEmpty)
    }

    @Test("run sessions are split out of the session list, keyed by task id")
    func splitSessions() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_000_500)
        let sessions = [
            SessionSummary(
                id: "run-old", path: URL(fileURLWithPath: "/s/run-old.jsonl"),
                cwd: root.appendingPathComponent("1203-090000").path,
                title: "offpeak prompt", modified: older, size: 10
            ),
            SessionSummary(
                id: "run-new", path: URL(fileURLWithPath: "/s/run-new.jsonl"),
                // pi records the cwd as it was handed over: no trailing slash, but be safe.
                cwd: root.appendingPathComponent("1203-090000").path + "/",
                title: "offpeak prompt", modified: newer, size: 10
            ),
            SessionSummary(
                id: "project", path: URL(fileURLWithPath: "/s/project.jsonl"),
                cwd: "/Users/apple/Documents/projects/pi-desktop-swift",
                title: "Fix the flaky test", modified: older, size: 10
            ),
        ]

        let split = OffpeakQueue.splitSessions(sessions, queueRoot: root)
        #expect(split.visible.map(\.id) == ["project"])
        #expect(split.runs["1203-090000"]?.id == "run-new")
    }

    @Test("a cwd that merely starts with the queue path is not a run session")
    func taskIdNeedsExactDirectory() {
        let root = URL(fileURLWithPath: "/Users/apple/.pi/offpeak/queue")
        #expect(OffpeakQueue.taskId(forCwd: "/Users/apple/.pi/offpeak/queue/1203-090000", queueRoot: root) == "1203-090000")
        #expect(OffpeakQueue.taskId(forCwd: "/Users/apple/.pi/offpeak/queue/1203-090000/", queueRoot: root) == "1203-090000")
        #expect(OffpeakQueue.taskId(forCwd: "/Users/apple/.pi/offpeak/queue-old/1203-090000", queueRoot: root) == nil)
        #expect(OffpeakQueue.taskId(forCwd: "/Users/apple/.pi/offpeak/queue", queueRoot: root) == nil)
        // A pi started from a subdirectory of a task is that task's run, not project work.
        #expect(OffpeakQueue.taskId(forCwd: "/Users/apple/.pi/offpeak/queue/1203-090000/sub", queueRoot: root) == "1203-090000")
    }
}

@Suite("offpeak claims")
struct OffpeakClaimTests {
    private func task(state: String) throws -> (URL, () -> Void) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("1203-000000")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "做一个测试任务\n".write(to: dir.appendingPathComponent("task.md"), atomically: true, encoding: .utf8)
        try "".write(to: dir.appendingPathComponent("journal.md"), atomically: true, encoding: .utf8)
        try state.write(to: dir.appendingPathComponent("state"), atomically: true, encoding: .utf8)
        return (root, { try? FileManager.default.removeItem(at: root) })
    }

    @Test("a claim whose process is alive reads as running")
    func claimAlive() throws {
        let (root, cleanup) = try task(state: "claimed-4242\n")
        defer { cleanup() }
        let tasks = OffpeakQueue.load(root: root, isRunning: { $0 == 4242 })
        #expect(tasks.first?.state == .running)
    }

    @Test("a stale claim reads as queued — the runner resets it on its next pass")
    func claimDead() throws {
        let (root, cleanup) = try task(state: "claimed-4242\n")
        defer { cleanup() }
        let tasks = OffpeakQueue.load(root: root, isRunning: { _ in false })
        #expect(tasks.first?.state == .pending)
    }

    @Test("done wins over everything")
    func done() throws {
        let (root, cleanup) = try task(state: "done\n")
        defer { cleanup() }
        let tasks = OffpeakQueue.load(root: root, isRunning: { _ in true })
        #expect(tasks.first?.state == .done)
    }
}

@Suite("offpeak lease")
struct OffpeakLeaseTests {
    @Test("the lease lives next to the other session status files, named by session id")
    func leasePath() {
        let home = URL(fileURLWithPath: "/Users/example")
        let session = home.appendingPathComponent(
            ".pi/agent/sessions/--Users-example--/2026-12-03T05-00-00-000Z_abcdef12-3456-7890.jsonl"
        )
        let url = OffpeakLease.url(forSession: session, home: home)
        #expect(url.path == "/Users/example/.pi/agent/session-status/2026-12-03T05-00-00-000Z_abcdef12-3456-7890.lease")
    }
}
