import Foundation

/// Timestamped milestones (`PiDeskPerf: …`) for the launch and quit paths.
///
/// Enabled with `PI_DESK_PERF=1`; it then also appends to `~/Library/Logs/PiDesk/perf.log`
/// so a quit can be inspected after the process is gone. Silent otherwise.
enum Perf {
    private static let enabled = ProcessInfo.processInfo.environment["PI_DESK_PERF"] == "1"
    private static var start = DispatchTime.now().uptimeNanoseconds

    /// Call before anything else so the first mark reads from process start.
    static func begin() {
        start = DispatchTime.now().uptimeNanoseconds
    }
    private static let lock = NSLock()

    static func mark(_ label: String) {
        guard enabled else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let ms = now > start ? Double(now - start) / 1_000_000 : 0
        let line = String(format: "%.0fms %@", ms, label)
        NSLog("PiDeskPerf: %@", line)
        append(line)
    }

    /// Resolved once at startup: `NSHomeDirectory()` takes Foundation locks that a
    /// thread can end up waiting on while the main thread is inside `exit()`.
    private static var rawPath: String = ""
    private static let rawLock = NSLock()

    static func prepareRawPath() {
        rawLock.lock()
        rawPath = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Logs/PiDesk/perf.log")
        rawLock.unlock()
    }

    /// Lock-free, Foundation-free mark for the quit path.
    static func raw(_ label: String) {
        guard enabled else { return }
        rawLock.lock()
        let path = rawPath
        rawLock.unlock()
        guard !path.isEmpty else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let ms = now > start ? Double(now - start) / 1_000_000 : 0
        let line = String(format: "%.0fms %@\n", ms, label)
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        if fd >= 0 {
            _ = line.withCString { write(fd, $0, strlen($0)) }
            close(fd)
        }
    }

    private static func append(_ line: String) {
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/PiDesk")
        let url = dir.appendingPathComponent("perf.log")
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = (line + "\n").data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.synchronize()
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}
