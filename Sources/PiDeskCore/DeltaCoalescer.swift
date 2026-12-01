import Foundation

/// Merges streamed text deltas before handing them to the UI.
///
/// A reply arrives as hundreds of small deltas; passing each one through means a hop to
/// the main actor and a re-render per token. Batches on a short interval keep the typing
/// feel while cutting that work by an order of magnitude. `flush()` must be called when a
/// run ends so the tail is never lost.
public final class DeltaCoalescer: @unchecked Sendable {
    private let interval: TimeInterval
    private let deliver: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "dev.dct74.pidesk.delta")
    private let lock = NSLock()
    private var buffer = ""
    private var scheduled = false

    public init(interval: TimeInterval = 0.04, deliver: @escaping @Sendable (String) -> Void) {
        self.interval = interval
        self.deliver = deliver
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
    public func flush() {
        drain()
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
