import Foundation
import PiDeskCore

@MainActor
extension AppStore {
    /// `~/.pi/offpeak/queue` — the offpeak skill writes one directory per queued task.
    var offpeakQueueRoot: URL { OffpeakQueue.defaultRoot() }

    /// Dismissal times, next to the session snapshot.
    var offpeakSeenURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/PiDesk/offpeak-seen.json")
    }

    /// `~/.pi/agent/session-status/<session-id>.lease` tells the offpeak runner that this
    /// session is open in Pi Desk, so it must not append to it. The runner falls back to the
    /// file's modification time, which looks quiet while somebody is only reading.
    var sessionLeaseURL: URL? {
        currentSessionPath.map { OffpeakLease.url(forSession: $0) }
    }

    /// Called when a session is opened and on a timer while it stays open.
    func writeSessionLease() {
        guard let url = sessionLeaseURL else { return }
        let body = "\(ProcessInfo.processInfo.processIdentifier)\n"
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? body.write(to: url, atomically: true, encoding: .utf8)
    }

    func removeSessionLease() {
        guard let url = sessionLeaseURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Reads the queue and the dismissal file off the main thread; the sidebar only reads
    /// the published results.
    func refreshOffpeakTasks() {
        let root = offpeakQueueRoot
        let seenURL = offpeakSeenURL
        Task {
            let result = await OffpeakQueue.readInBackground(root: root, seenURL: seenURL)
            offpeakTasks = result.tasks
            offpeakSeen = result.seen
        }
    }

    /// A queue row is opened, not selected: with a run session it continues the worker's
    /// transcript, otherwise the journal is the only result there is.
    func openOffpeakTask(_ task: OffpeakTask) {
        selectedOffpeakTaskId = task.id
        markOffpeakSeen(task.id)
        if let run = offpeakRunSessions[task.id] {
            Task { await open(session: run) }
        } else {
            preview(task.journalPath)
        }
    }

    /// A done task that was opened leaves the section; the timestamp keeps a task that
    /// keeps working (still pending, or run again later) visible.
    func markOffpeakSeen(_ id: String) {
        offpeakSeen[id] = Date()
        let seen = offpeakSeen
        let url = offpeakSeenURL
        DispatchQueue.global(qos: .utility).async { OffpeakSeenStore.save(seen, to: url) }
    }
}
