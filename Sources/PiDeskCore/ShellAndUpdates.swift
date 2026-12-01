import Foundation

/// Runs a command and captures its output. Used by the docked terminal and by
/// the `pi --version` probe.
public struct ShellResult: Sendable {
    public let status: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool

    public var succeeded: Bool { status == 0 && !timedOut }
}

/// Output collected by the two pipe readers.
private final class ShellOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()

    func setStdout(_ data: Data) {
        lock.lock(); stdoutData = data; lock.unlock()
    }

    func setStderr(_ data: Data) {
        lock.lock(); stderrData = data; lock.unlock()
    }

    var stdout: String {
        lock.lock(); defer { lock.unlock() }
        return String(data: stdoutData, encoding: .utf8) ?? ""
    }

    var stderr: String {
        lock.lock(); defer { lock.unlock() }
        return String(data: stderrData, encoding: .utf8) ?? ""
    }
}

public enum ShellRunner {
    public static func run(
        _ executable: URL,
        arguments: [String] = [],
        currentDirectory: URL? = nil,
        environment: [String: String]? = nil,
        timeout: TimeInterval = 5,
        stdinText: String? = nil
    ) async -> ShellResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runSync(
                    executable: executable,
                    arguments: arguments,
                    currentDirectory: currentDirectory,
                    environment: environment,
                    timeout: timeout,
                    stdinText: stdinText
                ))
            }
        }
    }

    public static func runShellCommand(
        _ command: String,
        currentDirectory: URL?,
        timeout: TimeInterval = 120
    ) async -> ShellResult {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return await run(
            URL(fileURLWithPath: shell),
            arguments: ["-lc", command],
            currentDirectory: currentDirectory,
            timeout: timeout
        )
    }

    static func runSync(
        executable: URL,
        arguments: [String],
        currentDirectory: URL?,
        environment: [String: String]?,
        timeout: TimeInterval,
        stdinText: String?
    ) -> ShellResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let currentDirectory {
            process.currentDirectoryURL = currentDirectory
        }
        if let environment {
            process.environment = environment
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = stdinPipe

        do {
            try process.run()
        } catch {
            return ShellResult(status: -1, stdout: "", stderr: error.localizedDescription, timedOut: false)
        }

        if let stdinText, let data = stdinText.data(using: .utf8) {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: data)
        }
        try? stdinPipe.fileHandleForWriting.close()

        // Read before waiting so a chatty command cannot fill the pipe buffer. The two
        // readers run on different queues, so the collected data is handed over under a
        // lock instead of being written into shared `var`s.
        let output = ShellOutput()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            output.setStdout(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            output.setStderr(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        let deadline = Date().addingTimeInterval(timeout)
        var timedOut = false
        while process.isRunning {
            if Date() > deadline {
                timedOut = true
                process.terminate()
                break
            }
            usleep(15_000)
        }
        process.waitUntilExit()
        // A compound command (`a && b`) forks children; killing the shell leaves them
        // holding the pipe, so waiting out the full grace period froze the caller for
        // seconds after it had already given up. Wait briefly, then return what we have.
        _ = group.wait(timeout: .now() + 1)

        return ShellResult(
            status: timedOut ? -2 : process.terminationStatus,
            stdout: output.stdout,
            stderr: output.stderr,
            timedOut: timedOut
        )
    }
}

public struct PiUpdateInfo: Sendable, Equatable {
    public let currentVersion: String?
    public let latestVersion: String?
    public let updateAvailable: Bool

    public init(currentVersion: String?, latestVersion: String?) {
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.updateAvailable = {
            guard let currentVersion, let latestVersion else { return false }
            return VersionCompare.isNewer(latestVersion, than: currentVersion)
        }()
    }
}

/// Checks `pi.dev` (the endpoint the pi CLI itself uses) for the latest release,
/// and reports the app's own version from the bundle.
public enum UpdateChecker {
    public static let latestPiVersionURL = URL(string: "https://pi.dev/api/latest-version")!

    public static func parseLatestPiVersion(_ body: String) -> String? {
        guard let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        guard let version = object["version"] as? String else { return nil }
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func latestPiVersion(session: URLSession = .shared, timeout: TimeInterval = 10) async -> String? {
        var request = URLRequest(url: latestPiVersionURL)
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "accept")
        guard let (data, response) = try? await session.data(for: request) else { return nil }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return parseLatestPiVersion(String(decoding: data, as: UTF8.self))
    }

    public static func installedPiVersion(executable: URL) async -> String? {
        let result = await ShellRunner.run(executable, arguments: ["--version"], timeout: 5)
        let combined = result.stdout + "\n" + result.stderr
        for line in combined.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let match = trimmed.range(of: #"v?\d+\.\d+(\.\d+)?"#, options: .regularExpression) {
                return String(trimmed[match]).hasPrefix("v") ? String(String(trimmed[match]).dropFirst()) : String(trimmed[match])
            }
        }
        return nil
    }

    public static func check(executable: URL, session: URLSession = .shared) async -> PiUpdateInfo {
        async let current = installedPiVersion(executable: executable)
        async let latest = latestPiVersion(session: session)
        return await PiUpdateInfo(currentVersion: current, latestVersion: latest)
    }

    public static var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
    }
}
