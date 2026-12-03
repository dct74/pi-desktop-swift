import Foundation

/// A task queued by the `offpeak` skill: one directory per task under
/// `~/.pi/offpeak/queue/`, holding the instruction (`task.md`), the worker's progress
/// notes (`journal.md`), its output (`log`) and the completion marker (`state`).
///
/// The worker runs `pi` with the task directory as its working directory, so a run
/// session is recognised by the working directory recorded in its transcript.
public struct OffpeakTask: Identifiable, Equatable, Sendable {
    /// On disk `state` is `pending`, `done`, or `claimed-<pid>` while a worker is running
    /// (the runner writes the claim, so two dispatchers cannot pick the same task).
    public enum State: String, Sendable, CaseIterable {
        case pending
        case running
        case done
    }

    public let id: String
    /// The task directory, which is also the worker's working directory.
    public let directory: URL
    public let title: String
    public let state: State
    /// Last progress: the newer of `journal.md` and `state`.
    public let updated: Date
    public let hasJournal: Bool

    public init(
        id: String,
        directory: URL,
        title: String,
        state: State,
        updated: Date,
        hasJournal: Bool
    ) {
        self.id = id
        self.directory = directory
        self.title = title
        self.state = state
        self.updated = updated
        self.hasJournal = hasJournal
    }

    public var journalPath: String {
        directory.appendingPathComponent("journal.md").path
    }
}

public enum OffpeakQueue {
    /// Same bound `SessionStore` uses for session titles: a row is one line.
    public static let titleLimit = 80
    /// The first line is all that is read, and an instruction can be tens of KB.
    private static let headLimit = 8 * 1024

    /// `~/.pi/offpeak/queue`. `PI_CODING_AGENT_DIR` does not move this: the skill reads
    /// the real home too.
    public static func defaultRoot(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let home = env["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent(".pi/offpeak/queue", isDirectory: true)
    }

    /// One listing plus a few small reads per task. `isRunning` is injectable so a test
    /// does not need a live worker process.
    public static func load(root: URL, isRunning: (Int32) -> Bool = processGroupIsAlive) -> [OffpeakTask] {
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var tasks: [OffpeakTask] = []
        for child in children {
            let isDirectory = (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard isDirectory, let task = task(at: child, isRunning: isRunning) else { continue }
            tasks.append(task)
        }
        // What needs attention first: a run under way, then the queue, then the results.
        return tasks.sorted {
            if $0.state != $1.state { return priority($0.state) < priority($1.state) }
            if $0.updated != $1.updated { return $0.updated > $1.updated }
            return $0.id < $1.id
        }
    }

    /// Queue rows and dismissal times in one background hop: the sidebar needs both, and
    /// neither read belongs on the main thread. Both files are small, so this is one
    /// directory listing rather than the session store's parallel scan.
    public static func read(root: URL, seenURL: URL) -> (tasks: [OffpeakTask], seen: [String: Date]) {
        (load(root: root), OffpeakSeenStore.load(from: seenURL))
    }

    public static func readInBackground(
        root: URL,
        seenURL: URL
    ) async -> (tasks: [OffpeakTask], seen: [String: Date]) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: read(root: root, seenURL: seenURL))
            }
        }
    }

    /// Opening a done task dismisses it: it leaves the section until its files change
    /// again. A pending task always stays — nothing about it is finished, so nothing was
    /// dismissed, and a task opened while it ran still shows up as done afterwards
    /// (`seen` is older than the journal the worker keeps writing).
    public static func visible(_ tasks: [OffpeakTask], seen: [String: Date]) -> [OffpeakTask] {
        tasks.filter { task in
            guard task.state == .done, let seenAt = seen[task.id] else { return true }
            return seenAt < task.updated
        }
    }

    /// The worker runs `pi` with `cwd` = the task directory, so the cwd recorded in the
    /// transcript names the task. Anything below the queue root belongs to the task in its
    /// first component: a `pi` started from a subdirectory of a task directory is still
    /// that task's run, never project work.
    public static func taskId(forCwd cwd: String, queueRoot: URL) -> String? {
        var path = cwd
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let root = queueRoot.standardizedFileURL.path
        guard path.hasPrefix(root + "/") else { return nil }
        let rest = path.dropFirst(root.count + 1)
        guard let id = rest.split(separator: "/").first, !id.isEmpty else { return nil }
        return String(id)
    }

    /// Splits a session listing into the rows the project sections show and the run
    /// sessions, keyed by task id. A run session is noise in the project list: it carries
    /// the worker's prompt as its title and sorts above everything else.
    public static func splitSessions(
        _ sessions: [SessionSummary],
        queueRoot: URL
    ) -> (visible: [SessionSummary], runs: [String: SessionSummary]) {
        var visible: [SessionSummary] = []
        var runs: [String: SessionSummary] = [:]
        visible.reserveCapacity(sessions.count)
        for session in sessions {
            guard let id = taskId(forCwd: session.cwd, queueRoot: queueRoot) else {
                visible.append(session)
                continue
            }
            // A task re-run in a later window appends to the same directory: keep the
            // most recent transcript for the row.
            if let existing = runs[id], existing.modified >= session.modified { continue }
            runs[id] = session
        }
        return (visible, runs)
    }

    /// `worker.pid` holds the worker's process group id (started with
    /// `start_new_session`), so the group answers for the whole run — the `pi` process
    /// and the bash children it spawned.
    public static func processGroupIsAlive(_ pgid: Int32) -> Bool {
        pgid > 0 && kill(-pgid, 0) == 0
    }

    // MARK: - one task

    static func task(at directory: URL, isRunning: (Int32) -> Bool) -> OffpeakTask? {
        let id = directory.lastPathComponent
        guard !id.isEmpty else { return nil }

        let marker = readHead(directory.appendingPathComponent("state"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let instruction = readHead(directory.appendingPathComponent("task.md")) ?? ""
        // The skill writes both files when it queues a task; anything else in the queue
        // directory is not one.
        guard marker != nil || !instruction.isEmpty else { return nil }

        let journal = directory.appendingPathComponent("journal.md")
        let updated = [
            modification(of: journal),
            modification(of: directory.appendingPathComponent("state")),
        ].compactMap { $0 }.max() ?? modification(of: directory) ?? .distantPast

        let state: OffpeakTask.State
        switch marker {
        case "done": state = .done
        // `claimed-<pid>`: a worker holds the task. A stale claim (dead pid) reads as
        // queued, because the runner resets it on its next pass.
        case let value? where value.hasPrefix("claimed-"):
            let claimedPID = Int32(value.dropFirst("claimed-".count))
            state = claimedPID.map(isRunning) == true ? .running : .pending
        // A queued task that has not run yet, or one whose worker is between windows.
        case "pending", nil: state = workerIsAlive(directory, isRunning: isRunning) ? .running : .pending
        // Unknown marker: not finished, so treat it as queued rather than as a result.
        default: state = .pending
        }

        return OffpeakTask(
            id: id,
            directory: directory,
            title: title(fromTaskMarkdown: instruction, fallback: id),
            state: state,
            updated: updated,
            hasJournal: FileManager.default.fileExists(atPath: journal.path)
        )
    }

    static func workerIsAlive(_ directory: URL, isRunning: (Int32) -> Bool) -> Bool {
        guard let raw = readHead(directory.appendingPathComponent("worker.pid")),
              let pgid = Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return false }
        return isRunning(pgid)
    }

    /// The task is written verbatim from the user's instruction, so the first non-empty
    /// line is its own summary. Heading marks are stripped so a `# …` task reads like the
    /// others, and the row is one line like a session title.
    static func title(fromTaskMarkdown text: String, fallback: String) -> String {
        let line = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        let title = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? fallback : String(title.prefix(titleLimit))
    }

    static func priority(_ state: OffpeakTask.State) -> Int {
        switch state {
        case .running: return 0
        case .pending: return 1
        case .done: return 2
        }
    }

    static func readHead(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: headLimit), !data.isEmpty else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func modification(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}

/// Task id → the moment its row was opened, stored next to the session snapshot.
/// `state` on disk has no "seen" notion, and the section has to survive a relaunch.
/// The lease Pi Desk writes for the session it has open. The offpeak runner reads it and
/// leaves that session alone, because appending to a file somebody is reading would break
/// the transcript.
public enum OffpeakLease {
    public static func url(forSession session: URL, home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> URL {
        let id = session.deletingPathExtension().lastPathComponent
        return home.appendingPathComponent(".pi/agent/session-status/\(id).lease")
    }
}

public enum OffpeakSeenStore {
    public static func load(from url: URL) -> [String: Date] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let raw = try decoder.singleValueContainer().decode(String.self)
            guard let date = date(from: raw) else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath,
                    debugDescription: "Not an ISO 8601 date: \(raw)"
                ))
            }
            return date
        }
        return (try? decoder.decode([String: Date].self, from: data)) ?? [:]
    }

    /// Milliseconds matter here: the section hides a done task only while `seen` is newer
    /// than the task's files, so a timestamp rounded to the second could bring back a row
    /// the user just opened.
    public static func save(_ seen: [String: Date], to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(fractional.string(from: date))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(seen) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
    }

    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static func date(from raw: String) -> Date? {
        fractional.date(from: raw) ?? plain.date(from: raw)
    }
}
