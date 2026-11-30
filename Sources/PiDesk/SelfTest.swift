import Foundation
import PiDeskCore

/// Headless verification of the whole M1 pipeline: discovery → spawn
/// `pi --mode rpc` → state → session list → open a session → messages.
///
/// Run with `PiDesk --selftest` (add `--selftest-send` to also send a prompt).
enum SelfTest {
    static func run(sendPrompt: Bool) {
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            let status = await perform(sendPrompt: sendPrompt)
            semaphore.signal()
            exit(status)
        }
        semaphore.wait()
    }

    private static func perform(sendPrompt: Bool) async -> Int32 {
        var failures: [String] = []

        func check(_ name: String, _ condition: Bool, _ detail: String = "") {
            let mark = condition ? "OK  " : "FAIL"
            print("\(mark) \(name)\(detail.isEmpty ? "" : "  \(detail)")")
            if !condition { failures.append(name) }
        }

        guard let binary = PiDiscovery.locate() else {
            print("FAIL pi discovery: no binary found")
            return 1
        }
        print("pi binary: \(binary.url.path) (\(binary.source))")

        let store = SessionStore()
        let started = Date()
        let sessions = store.listSessions()
        let listMs = Int(Date().timeIntervalSince(started) * 1000)
        let named = sessions.filter(\.isNamed).count
        check("session scan", sessions.count > 0, "\(sessions.count) sessions (\(named) named) in \(listMs)ms")
        check("session scan cached", store.listSessions().count == sessions.count)

        guard let sample = sessions.first else {
            print("FAIL no session to open")
            return 1
        }
        print("opening: \(sample.title)  (\(sample.size / 1024) KB)")

        let controller = PiSessionController(binary: binary, workingDirectory: URL(fileURLWithPath: sample.cwd))
        controller.onEvent = { _ in }
        do {
            try controller.start()
        } catch {
            print("FAIL spawn: \(error.localizedDescription)")
            return 1
        }
        defer { controller.stop() }

        do {
            let state = try await controller.state()
            check("get_state", state["sessionId"] != nil, "model=\((state["model"] as? JsonObject)?["id"] ?? "-")")
        } catch {
            print("FAIL get_state: \(error.localizedDescription)")
            return 1
        }

        let switchStarted = Date()
        do {
            try await controller.switchSession(path: sample.path)
            let switchMs = Int(Date().timeIntervalSince(switchStarted) * 1000)
            check("switch_session", true, "\(switchMs)ms")
        } catch {
            print("FAIL switch_session: \(error.localizedDescription)")
            return 1
        }

        let fetchStarted = Date()
        do {
            let messages = try await controller.messages()
            let fetchMs = Int(Date().timeIntervalSince(fetchStarted) * 1000)
            check("get_messages", messages.count > 0, "\(messages.count) messages in \(fetchMs)ms")
            if let last = messages.last(where: { $0.role == .assistant }) {
                let preview = last.text.replacingOccurrences(of: "\n", with: " ").prefix(70)
                print("last assistant: \(preview)")
            }
        } catch {
            print("FAIL get_messages: \(error.localizedDescription)")
            return 1
        }

        // M3 surface: models, thinking levels, tree, queue, compaction switch.
        do {
            let models = try await controller.availableModels()
            check("get_available_models", !models.isEmpty, "\(models.count) models, first=\(models.first?.stableId ?? "-")")
            let levels = try await controller.thinkingLevels()
            check("get_available_thinking_levels", !levels.isEmpty, levels.joined(separator: ","))
            let tree = try await controller.sessionTree()
            check("get_tree", !tree.isEmpty, "\(tree.count) rows, leaf=\(tree.first(where: \.isLeaf)?.id ?? "-")")
            let queue = try await controller.clearQueue()
            check("clear_queue", queue.total == 0, "steering=\(queue.steering.count) followUp=\(queue.followUp.count)")
            let forks = try await controller.forkOptions()
            check("get_fork_messages", true, "\(forks.count) fork points")
        } catch {
            print("FAIL M3 probe: \(error.localizedDescription)")
            return 1
        }

        if sendPrompt {
            do {
                try await controller.sendPrompt("Reply with exactly: pong")
                check("prompt accepted", true)
            } catch {
                print("FAIL prompt: \(error.localizedDescription)")
                return 1
            }
        }

        print(failures.isEmpty ? "\nselftest passed" : "\nselftest failed: \(failures.joined(separator: ", "))")
        return failures.isEmpty ? 0 : 1
    }
}
