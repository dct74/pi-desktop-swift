import Foundation
import Testing
@testable import PiDeskCore

/// End-to-end check of the extension UI bridge: a fake pi asks a confirm dialog
/// and reports back whatever response we send.
@Suite("extension UI bridge")
struct ExtensionBridgeTests {
    private func makeController() -> PiSessionController? {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fake-pi-extension.py")
        guard FileManager.default.fileExists(atPath: script.path) else { return nil }

        let client = RpcClient(
            executable: URL(fileURLWithPath: "/usr/bin/python3"),
            workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()),
            baseArguments: [],
            extraArguments: [script.path]
        )
        return PiSessionController(client: client)
    }

    @Test("dialog requests surface and responses reach pi")
    func confirmRoundTrip() async throws {
        guard let controller = makeController() else { return }

        let dialogs = LockedBox<[ExtensionDialog]>([])
        controller.onEvent = { event in
            if case let .extensionDialog(dialog) = event {
                dialogs.mutate { $0.append(dialog) }
            }
        }
        try controller.start()
        defer { controller.stop() }

        // The fake emits the request as soon as it sees the first command.
        _ = try await controller.state()
        try await waitUntil { !dialogs.value.isEmpty }

        let dialog = try #require(dialogs.value.first)
        #expect(dialog.id == "dlg-1")
        #expect(dialog.kind == .confirm)
        #expect(dialog.title == "Proceed?")
        #expect(dialog.timeoutMs == 30_000)

        controller.respond(to: dialog.id, value: nil, confirmed: true)
        try await waitUntil { (try? await controller.state()["confirmed"] as? Bool) == true }

        let state = try await controller.state()
        #expect(state["confirmed"] as? Bool == true)
    }

    @Test("cancelling reports a cancelled dialog")
    func cancelRoundTrip() async throws {
        guard let controller = makeController() else { return }
        try controller.start()
        defer { controller.stop() }

        _ = try await controller.state()
        try await Task.sleep(nanoseconds: 150_000_000)

        controller.respond(to: "dlg-1")
        try await waitUntil { (try? await controller.state()["responded"] as? Bool) == true }

        let state = try await controller.state()
        #expect(state["responded"] as? Bool == true)
        #expect(state["confirmed"] as? Bool == nil, "a cancelled confirm must not report true/false")
    }

    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @escaping () async throws -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try await condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        Issue.record("condition not met within \(timeout)s")
    }
}

/// Tiny thread-safe box for collecting events from the RPC read queue.
final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) { storage = value }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func mutate(_ body: (inout Value) -> Void) {
        lock.lock()
        body(&storage)
        lock.unlock()
    }
}
