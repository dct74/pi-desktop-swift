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

    @Test("terminateAll signals every tracked child")
    func terminateAllClearsRegistry() {
        let before = ChildProcessRegistry.count
        ChildProcessRegistry.register(999_002)
        ChildProcessRegistry.terminateAll()
        #expect(ChildProcessRegistry.count == 0)
        #expect(!ChildProcessRegistry.contains(999_002))
        if before > 0 { ChildProcessRegistry.register(999_003) }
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
