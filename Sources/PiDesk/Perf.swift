import Foundation

/// Timestamped milestones for the launch and quit paths, appended to
/// `~/Library/Logs/PiDesk/perf.log` as `<epoch-seconds> <label>`.
///
/// Always on: the log is a handful of lines per launch, and the interesting failures only
/// happen on a normally launched copy — asking someone to relaunch from a terminal changes
/// the very thing under test. The file is reset when it grows past 256 KB.
enum Perf {
    private static var start = DispatchTime.now().uptimeNanoseconds
    private static var path = ""

    static func begin() {
        start = DispatchTime.now().uptimeNanoseconds
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/PiDesk")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("perf.log")
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 256 * 1024 {
            try? FileManager.default.removeItem(at: url)
        }
        path = url.path
    }

    /// Anything that takes a Foundation call is fine here; the quit path uses `raw`.
    static func mark(_ label: String) {
        NSLog("PiDeskPerf: %@", label)
        raw(label)
    }

    /// Lock-free, Foundation-free. Used on the quit path, where Foundation calls can block
    /// behind the main thread.
    static func raw(_ label: String) {
        guard !path.isEmpty else { return }
        var ts = timeval()
        gettimeofday(&ts, nil)
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = now > start ? Double(now - start) / 1_000_000 : 0
        let line = String(format: "%.3f +%.0fms %@\n", Double(ts.tv_sec) + Double(ts.tv_usec) / 1_000_000, elapsed, label)
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return }
        _ = line.withCString { write(fd, $0, strlen($0)) }
        close(fd)
    }

    /// Logs whenever the main thread is unresponsive for longer than 200 ms — the usual
    /// reason a key press looks like it was ignored.
    static func startMainThreadWatchdog() {
        let thread = Thread {
            while true {
                Thread.sleep(forTimeInterval: 0.25)
                let sent = DispatchTime.now().uptimeNanoseconds
                DispatchQueue.main.async {
                    let waited = Double(DispatchTime.now().uptimeNanoseconds &- sent) / 1_000_000
                    if waited > 200 {
                        raw(String(format: "main.blocked %.0fms", waited))
                    }
                }
            }
        }
        thread.start()
    }

    /// Records, from outside this process, when the app process actually disappears.
    /// Without it "the log ends but the icon was still there" cannot be told apart from
    /// "the log ends and the process was gone".
    static func spawnDeathWatcher() {
        guard !path.isEmpty else { return }
        let pid = getpid()
        let script = """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.02; done
        printf '%s watcher.gone\n' "$(date +%s.%N)" >> '\(path)'
        """
        var argv: [UnsafeMutablePointer<CChar>?] = [
            strdup("/bin/sh"), strdup("-c"), strdup(script), nil
        ]
        var childPid = pid_t(0)
        posix_spawn(&childPid, "/bin/sh", nil, nil, &argv, environ)
        argv.forEach { free($0) }
    }

    /// Where the app came from — a terminal launch and a Finder launch differ in ways that
    /// matter for quitting (parent process, inherited environment, stdio).
    static func logLaunchContext() {
        let parentPID = getppid()
        var name = "?"
        var buffer = [CChar](repeating: 0, count: 4096)
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, parentPID]
        var size = buffer.count
        if sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 {
            // procargs2 starts with argc, then the executable path.
            let bytes = buffer.map { UInt8(bitPattern: $0) }
            let start = MemoryLayout<Int32>.size
            if let end = bytes[start...].firstIndex(of: 0) {
                name = String(decoding: bytes[start..<end], as: UTF8.self)
            }
        }
        let tty = isatty(STDERR_FILENO) == 1 ? "yes" : "no"
        let args = CommandLine.arguments.dropFirst().joined(separator: " ")
        mark("launch ppid=\(parentPID)(\(name)) tty=\(tty) args=[\(args)] cwd=\(FileManager.default.currentDirectoryPath)")
    }
}
