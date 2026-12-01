import Foundation
import Testing
@testable import PiDeskCore

@Suite("rpc client")
struct RpcClientTests {
    private func makeClient() -> RpcClient? {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fake-pi.py")
        guard FileManager.default.fileExists(atPath: script.path) else { return nil }
        return RpcClient(
            executable: URL(fileURLWithPath: "/usr/bin/python3"),
            workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()),
            baseArguments: [],
            extraArguments: [script.path]
        )
    }

    @Test("fast responses are never missed")
    func noResponseRace() async throws {
        guard let client = makeClient() else { return }
        try client.start()
        defer { client.stop() }

        // The fake answers in microseconds; a client that writes before
        // registering its continuation loses the first response.
        for index in 0..<40 {
            let data = try await client.request("get_state")
            #expect(data["ok"] as? Bool == true)
            #expect(data["echo"] as? String == "get_state", "request \(index) answered out of turn")
        }
    }

    @Test("requests are correlated by id under concurrency")
    func concurrentRequests() async throws {
        guard let client = makeClient() else { return }
        try client.start()
        defer { client.stop() }

        let types = ["get_state", "get_messages", "get_tree", "get_commands", "clear_queue"]
        let results = try await withThrowingTaskGroup(of: (String, String?).self) { group in
            for type in types {
                group.addTask {
                    let data = try await client.request(type)
                    return (type, data["echo"] as? String)
                }
            }
            var collected: [(String, String?)] = []
            for try await value in group { collected.append(value) }
            return collected
        }
        for (requested, echoed) in results {
            #expect(echoed == requested)
        }
    }

    @Test("stop() fails in-flight requests instead of hanging")
    func stopFailsPending() async throws {
        guard let client = makeClient() else { return }
        try client.start()
        client.stop()

        do {
            _ = try await client.request("get_state", timeout: 5)
            Issue.record("expected the request to fail after stop()")
        } catch {
            #expect(error is RpcError)
        }
    }
}

@Suite("child process registry")
struct ChildProcessRegistryTests {
    @Test("a spawned child is tracked and dropped when the client stops")
    func tracksRealChild() async throws {
        guard let client = makeTestClient() else { return }
        try client.start()
        let pid = try #require(client.childPID)
        #expect(ChildProcessRegistry.contains(pid))
        #expect(ChildProcessRegistry.count > 0)

        client.stop()
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(!ChildProcessRegistry.contains(pid))
    }

    private func makeTestClient() -> RpcClient? {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fake-pi.py")
        guard FileManager.default.fileExists(atPath: script.path) else { return nil }
        return RpcClient(
            executable: URL(fileURLWithPath: "/usr/bin/python3"),
            workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()),
            baseArguments: [],
            extraArguments: [script.path]
        )
    }
}

@Suite("delta coalescing")
struct DeltaCoalescerTests {
    @Test("deltas are batched, and flush delivers the tail immediately")
    func batches() async throws {
        let box = Box()
        let coalescer = DeltaCoalescer(interval: 0.05) { text in box.append(text) }

        for i in 0..<50 { coalescer.append("x\(i) ") }
        try await Task.sleep(nanoseconds: 150_000_000)

        let batched = box.values
        #expect(!batched.isEmpty)
        #expect(batched.count < 50, "50 deltas should arrive in a handful of batches")
        #expect(batched.joined().contains("x49"), "the last delta must be delivered")

        coalescer.append("tail")
        coalescer.flush()
        #expect(box.values.last == "tail")
    }

    @Test("an empty append never schedules a delivery")
    func ignoresEmpty() async throws {
        let box = Box()
        let coalescer = DeltaCoalescer(interval: 0.02) { text in box.append(text) }
        coalescer.append("")
        coalescer.flush()
        #expect(box.values.isEmpty)
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []
        var values: [String] {
            lock.lock(); defer { lock.unlock() }
            return storage
        }
        func append(_ text: String) {
            lock.lock(); storage.append(text); lock.unlock()
        }
    }
}

@Suite("pending timeouts")
struct PendingTimeoutTests {
    @Test("a request that pi never answers fails with its own command name")
    func sweepsExpiredRequests() async throws {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fake-pi-silent.py")
        guard FileManager.default.fileExists(atPath: script.path) else { return }

        let client = RpcClient(
            executable: URL(fileURLWithPath: "/usr/bin/python3"),
            workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()),
            baseArguments: [],
            extraArguments: [script.path]
        )
        try client.start()
        defer { client.stop() }

        do {
            _ = try await client.request("get_state", timeout: 0.3)
            Issue.record("expected a timeout")
        } catch let error as RpcError {
            guard case let .timedOut(command, _) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(command == "get_state")
        }
    }
}
