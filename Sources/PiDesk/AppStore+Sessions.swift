import Foundation
import SwiftUI
import PiDeskCore

@MainActor
extension AppStore {
    func open(session: SessionSummary) async {
        guard let controller else { return }
        guard currentSessionPath != session.path else { return }
        currentSessionPath = session.path
        selectedSessionPath = session.path
        notices = []
        setMessages([])
        streamingText = ""
        isStreaming = false
        resetPaging()
        status = "Opening \(session.title)…"
        do {
            try await controller.switchSession(path: session.path)
            setMessages(try await controller.messages())
            pinTranscriptToBottom()
            await refreshState()
            settleTranscriptAtBottom(quick: true)
            writeSessionLease()
            status = session.cwd
        } catch {
            status = error.localizedDescription
            // A blank transcript looks like a bug: say why the session did not open.
            notices.append(Notice(text: "Could not open \(session.title): \(error.localizedDescription)", level: "error"))
        }
    }

    func startNewSession() {
        guard let controller else { return }
        Task {
            do {
                try await controller.newSession()
                currentSessionPath = nil
                selectedSessionPath = nil
                selectedOffpeakTaskId = nil
                notices = []
                removeSessionLease()
                setMessages([])
                streamingText = ""
                resetPaging()
                await refreshState()
                status = "New session"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    /// pi renames the active session, so open it first, then rename.
    func rename(_ session: SessionSummary) {
        let alert = NSAlert()
        alert.messageText = "Rename session"
        alert.informativeText = "The name is stored as a session_info entry in the transcript."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = session.title
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            status = "Rename cancelled: empty name"
            return
        }

        Task {
            do {
                if currentSessionPath != session.path {
                    await open(session: session)
                }
                guard let controller else { return }
                try await controller.setSessionName(name)
                if let index = sessions.firstIndex(where: { $0.path == session.path }) {
                    let old = sessions[index]
                    sessions[index] = SessionSummary(
                        id: old.id,
                        path: old.path,
                        cwd: old.cwd,
                        title: name,
                        modified: old.modified,
                        size: old.size,
                        messageCount: old.messageCount,
                        isNamed: true
                    )
                }
                status = "Renamed to \(name)"
                refreshSessions()
            } catch {
                status = "Rename failed: \(error.localizedDescription)"
            }
        }
    }

    /// Opens the session first (forking applies to the active session) and shows
    /// the fork chooser.
    func forkFromSession(_ session: SessionSummary) {
        Task {
            if currentSessionPath != session.path {
                await open(session: session)
            }
            loadForkOptions()
            showForkSheet = true
        }
    }

    /// Deleting a session removes the JSONL file; confirmed via a modal alert.
    func confirmDelete(_ session: SessionSummary) {
        let alert = NSAlert()
        alert.messageText = "Delete this session?"
        alert.informativeText = "\(session.title)\n\n\(session.path.path)\n\nThe transcript file is removed from disk. This cannot be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            try FileManager.default.removeItem(at: session.path)
            if currentSessionPath == session.path {
                currentSessionPath = nil
                selectedSessionPath = nil
                setMessages([])
            }
            sessions.removeAll { $0.path == session.path }
            status = "Deleted \(session.title)"
        } catch {
            status = "Could not delete session: \(error.localizedDescription)"
        }
    }

    func loadSessionTree() {
        guard let controller else { return }
        Task {
            do {
                treeRows = try await controller.sessionTree()
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func loadForkOptions() {
        guard let controller else { return }
        Task {
            do {
                forkOptions = try await controller.forkOptions()
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func fork(from option: ForkOption) {
        guard let controller else { return }
        Task {
            do {
                let result = try await controller.fork(entryId: option.id)
                if result.cancelled {
                    status = "Fork cancelled"
                    return
                }
                composerText = result.text
                await reloadMessages()
                await refreshState()
                refreshUsage()
                refreshSessions()
                status = "Forked — the original prompt is back in the composer"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func cloneCurrentSession() {
        guard let controller else { return }
        Task {
            do {
                let cancelled = try await controller.cloneSession()
                if cancelled {
                    status = "Clone cancelled"
                    return
                }
                await reloadMessages()
                await refreshState()
                refreshSessions()
                status = "Session cloned"
            } catch {
                status = error.localizedDescription
            }
        }
    }
}
