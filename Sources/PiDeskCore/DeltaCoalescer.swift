import Foundation

/// Merges streamed text deltas before handing them to the UI.
///
/// A reply arrives as hundreds of small deltas; passing each one through means a hop to
/// the main actor and a re-render per token. Batches on a short interval keep the typing
/// feel while cutting that work by an order of magnitude. `flush()` must be called when a
/// run ends so the tail is never lost.
public final class DeltaCoalescer: @unchecked Sendable {
    private let interval: TimeInterval
    private var deliver: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "dev.dct74.pidesk.delta")
    private let lock = NSLock()
    private var buffer = ""
    private var scheduled = false

    public init(interval: TimeInterval = 0.04, deliver: @escaping @Sendable (String) -> Void = { _ in }) {
        self.interval = interval
        self.deliver = deliver
    }

    /// Sets the sink after construction, for owners that cannot reference `self` in `init`.
    public func connect(_ deliver: @escaping @Sendable (String) -> Void) {
        lock.lock()
        self.deliver = deliver
        lock.unlock()
    }

    public func append(_ text: String) {
        guard !text.isEmpty else { return }
        lock.lock()
        buffer += text
        let needsSchedule = !scheduled
        if needsSchedule { scheduled = true }
        lock.unlock()
        guard needsSchedule else { return }
        queue.asyncAfter(deadline: .now() + interval) { [weak self] in
            self?.drain()
        }
    }

    /// Delivers whatever is buffered right now (ignoring the interval).
    ///
    /// Runs on the coalescer's serial queue: a drain that already took a batch must finish
    /// delivering before this returns, otherwise a batch can land *after* the run ended
    /// (a ghost fragment under a finished reply).
    public func flush() {
        queue.sync { drain() }
    }

    /// Throws the buffer away — used when the transcript is replaced, so half a sentence
    /// cannot leak into the next session.
    public func discard() {
        lock.lock()
        buffer = ""
        scheduled = false
        lock.unlock()
    }

    private func drain() {
        lock.lock()
        let text = buffer
        buffer = ""
        scheduled = false
        lock.unlock()
        guard !text.isEmpty else { return }
        deliver(text)
    }
}
