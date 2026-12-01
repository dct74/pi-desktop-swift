import Foundation

/// Tracks the `pi` children this process spawned.
///
/// Quitting normally stops the runtime through `RpcClient.stop()`, but that path
/// takes a lock the read loop may hold. When the app is exiting it must be able to
/// clean up without waiting, so the pids are kept here, independent of any RPC
/// state.
public enum ChildProcessRegistry {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pids: Set<Int32> = []

    public static func register(_ pid: Int32) {
        lock.lock()
        pids.insert(pid)
        lock.unlock()
    }

    public static func unregister(_ pid: Int32) {
        lock.lock()
        pids.remove(pid)
        lock.unlock()
    }

    public static func contains(_ pid: Int32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pids.contains(pid)
    }

    /// Pids only, so the quit watchdog can signal them without touching any lock later.
    public static func snapshot() -> [Int32] {
        lock.lock()
        defer { lock.unlock() }
        return Array(pids)
    }

    public static var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return pids.count
    }

    /// Sends SIGTERM to every tracked child without touching RPC state.
    public static func terminateAll() {
        lock.lock()
        let snapshot = pids
        pids.removeAll()
        lock.unlock()
        for pid in snapshot {
            kill(pid, SIGTERM)
        }
    }
}
