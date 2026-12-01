import Foundation

public typealias JsonObject = [String: Any]

public enum RpcError: LocalizedError {
    case notRunning
    case spawnFailed(String)
    case timedOut(command: String, seconds: Double)
    case failed(command: String, message: String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .notRunning:
            return "pi is not running"
        case let .spawnFailed(message):
            return "Failed to start pi: \(message)"
        case let .timedOut(command, seconds):
            return "\(command) timed out after \(Int(seconds))s"
        case let .failed(command, message):
            return "\(command) failed: \(message)"
        case let .invalidResponse(message):
            return "Invalid response: \(message)"
        }
    }
}

/// Speaks `pi --mode rpc`: newline-delimited JSON on stdin/stdout.
///
/// Commands go out with a client-side `id`; responses come back with the same
/// id. Everything else on stdout is a session event and is handed to `onEvent`
/// on a background queue.
/// Shared state (`buffer`, `pending`, `process`, `stdinHandle`) is guarded by `lock`, so
/// the reader thread, the request timeouts and the caller can use it concurrently.
public final class RpcClient: @unchecked Sendable {
    public var onEvent: ((JsonObject) -> Void)?
    public var onClose: ((String) -> Void)?
    public var onStderr: ((String) -> Void)?

    private let executable: URL
    private let workingDirectory: URL
    private let baseArguments: [String]
    private let extraArguments: [String]

    private let lock = NSLock()
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var buffer = Data()
    private struct Pending {
        let deadline: DispatchTime
        let command: String
        let timeout: TimeInterval
        let finish: (Result<JsonObject, Error>) -> Void
    }

    private var pending: [String: Pending] = [:]
    private let writeLock = NSLock()
    private var sweeper: DispatchSourceTimer?
    private var requestCounter = 0
    private var closed = false

    private static let lineSeparator = UInt8(ascii: "\n")
    /// Set PI_DESK_DEBUG=1 to trace framing on stderr.
    private static let debugEnabled = ProcessInfo.processInfo.environment["PI_DESK_DEBUG"] == "1"

    private static func debug(_ message: @autoclosure () -> String) {
        guard debugEnabled else { return }
        FileHandle.standardError.write(Data("[rpc] \(message())\n".utf8))
    }

    public init(
        executable: URL,
        workingDirectory: URL,
        baseArguments: [String] = ["--mode", "rpc"],
        extraArguments: [String] = []
    ) {
        self.executable = executable
        self.workingDirectory = workingDirectory
        self.baseArguments = baseArguments
        self.extraArguments = extraArguments
    }

    public var executableURL: URL { executable }
    /// Pid of the spawned child, if any.
    public var childPID: Int32? {
        lock.lock()
        defer { lock.unlock() }
        return process?.processIdentifier
    }
    public var workingDirectoryURL: URL { workingDirectory }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return process?.isRunning == true && !closed
    }

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard process == nil else { return }

        let process = Process()
        let script = executable.resolvingSymlinksInPath()
        if ["js", "mjs", "cjs"].contains(script.pathExtension.lowercased()),
           let node = PiDiscovery.locateNode(prepending: [executable.deletingLastPathComponent().path]) {
            // Resolved npm entry point: run it with node instead of relying on
            // the shebang lookup.
            process.executableURL = node
            process.arguments = [script.path] + baseArguments + extraArguments
        } else {
            process.executableURL = executable
            process.arguments = baseArguments + extraArguments
        }
        process.currentDirectoryURL = workingDirectory

        var environment = ProcessInfo.processInfo.environment
        // A Finder-launched app gets a nearly empty PATH, and pi's
        // `#!/usr/bin/env node` shebang fails with exit 127 without node on it.
        let binaryDirectory = executable.deletingLastPathComponent().path
        environment["PATH"] = PiDiscovery.childPath(prepending: [binaryDirectory])
        process.environment = environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.ingest(data)
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            self?.onStderr?(text)
        }

        process.terminationHandler = { [weak self] finished in
            self?.handleTermination(status: finished.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            throw RpcError.spawnFailed(error.localizedDescription)
        }

        self.process = process
        self.stdinHandle = stdinPipe.fileHandleForWriting
        self.closed = false
        ChildProcessRegistry.register(process.processIdentifier)
        startSweeper()
    }

    public func stop() {
        lock.lock()
        if let pid = process?.processIdentifier {
            ChildProcessRegistry.unregister(pid)
        }
        let running = process
        process = nil
        stdinHandle = nil
        closed = true
        let waiting = pending
        pending.removeAll()
        lock.unlock()

        sweeper?.cancel()
        sweeper = nil
        for (_, entry) in waiting {
            entry.finish(.failure(RpcError.notRunning))
        }
        if let running, running.isRunning {
            running.terminate()
        }
    }

    /// Sends a command and waits for its response, returning the `data` object.
    ///
    /// The pending continuation is registered *before* the command is written:
    /// local commands (clear_queue, get_fork_messages) can answer in
    /// microseconds and the response would otherwise land before anyone listens.
    @discardableResult
    public func request(
        _ type: String,
        _ payload: JsonObject = [:],
        timeout: TimeInterval = 30
    ) async throws -> JsonObject {
        let id = nextRequestId()
        var command = payload
        command["type"] = type
        command["id"] = id
        let line = try encodeLine(command)

        return try await withCheckedThrowingContinuation { continuation in
            // Exactly one owner resumes the continuation: the thread that removes the
            // pending entry under `lock`. A plain "already resumed" flag cannot provide
            // that — `stop()`, the timeout sweeper and this write-failure path all race.
            lock.lock()
            guard !closed, let stdinHandle else {
                lock.unlock()
                continuation.resume(throwing: RpcError.notRunning)
                return
            }
            pending[id] = Pending(
                deadline: .now() + timeout,
                command: type,
                timeout: timeout,
                finish: { continuation.resume(with: $0) }
            )
            lock.unlock()

            do {
                try write(line, to: stdinHandle)
            } catch {
                lock.lock()
                let entry = pending.removeValue(forKey: id)
                lock.unlock()
                entry?.finish(.failure(RpcError.spawnFailed(error.localizedDescription)))
            }
        }
    }

    /// Writes a record without waiting for a response (protocol records such as
    /// `extension_ui_response` are not commands).
    public func send(_ record: JsonObject) throws {
        let line = try encodeLine(record)
        lock.lock()
        let handle = stdinHandle
        let isClosed = closed
        lock.unlock()
        guard let handle, !isClosed else { throw RpcError.notRunning }
        try write(line, to: handle)
    }

    /// Pipe writes are serialised on their own lock: holding `lock` across a write that
    /// can block (a full pipe while pi is busy) would also stop the reader thread from
    /// ingesting responses.
    private func write(_ line: Data, to handle: FileHandle) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        try handle.write(contentsOf: line)
    }

    // MARK: - Internals

    /// One timer for every pending request instead of a `asyncAfter` per request: a busy
    /// session used to leave dozens of them queued.
    private func startSweeper() {
        sweeper?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.sweepTimeouts() }
        timer.resume()
        sweeper = timer
    }

    private func sweepTimeouts() {
        let now = DispatchTime.now()
        lock.lock()
        let expired = pending.filter { $0.value.deadline < now }
        for (id, _) in expired { pending.removeValue(forKey: id) }
        lock.unlock()
        for (_, entry) in expired {
            entry.finish(.failure(RpcError.timedOut(command: entry.command, seconds: entry.timeout)))
        }
    }

    private func nextRequestId() -> String {
        lock.lock()
        defer { lock.unlock() }
        requestCounter += 1
        return "req_\(requestCounter)"
    }

    private func encodeLine(_ object: JsonObject) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
        data.append(RpcClient.lineSeparator)
        return data
    }

    private func ingest(_ data: Data) {
        var lines: [String] = []
        lock.lock()
        buffer.append(data)
        while let separatorIndex = buffer.firstIndex(of: RpcClient.lineSeparator) {
            let lineData = buffer[buffer.startIndex..<separatorIndex]
            buffer.removeSubrange(buffer.startIndex...separatorIndex)
            if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                lines.append(line)
            }
        }
        lock.unlock()

        RpcClient.debug("ingested \(data.count) bytes -> \(lines.count) line(s)")
        for line in lines {
            RpcClient.debug("line \(line.utf8.count) bytes")
            handleLine(line)
        }
    }

    private func handleLine(_ line: String) {
        guard let data = line.data(using: .utf8) else {
            RpcClient.debug("line could not be re-encoded as utf8 (\(line.utf8.count) bytes)")
            return
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? JsonObject else {
            do {
                _ = try JSONSerialization.jsonObject(with: data)
                RpcClient.debug("line parsed but top level is not an object (\(data.count) bytes)")
            } catch {
                let head = String(decoding: data.prefix(120), as: UTF8.self)
                let tail = String(decoding: data.suffix(120), as: UTF8.self)
                RpcClient.debug("json parse failed: \(error.localizedDescription) (\(data.count) bytes)")
                RpcClient.debug("  head: \(head)")
                RpcClient.debug("  tail: \(tail)")
            }
            return
        }

        if object["type"] as? String == "response", let id = object["id"] as? String {
            RpcClient.debug("response id=\(id) pending=\(pending.count)")
            lock.lock()
            let entry = pending.removeValue(forKey: id)
            lock.unlock()
            guard let completion = entry?.finish else { return }

            if object["success"] as? Bool == false {
                let message = object["error"] as? String ?? "unknown error"
                let command = object["command"] as? String ?? "command"
                completion(.failure(RpcError.failed(command: command, message: message)))
                return
            }
            let payload = object["data"] as? JsonObject ?? [:]
            completion(.success(payload))
            return
        }

        onEvent?(object)
    }

    private func handleTermination(status: Int32) {
        lock.lock()
        let pid = process?.processIdentifier
        closed = true
        let waiting = pending
        pending.removeAll()
        lock.unlock()

        if let pid { ChildProcessRegistry.unregister(pid) }
        for (_, entry) in waiting {
            entry.finish(.failure(RpcError.notRunning))
        }
        onClose?("pi exited with status \(status)")
    }
}
