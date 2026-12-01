import CoreGraphics

/// Decides when the transcript has finished scrolling to its end.
///
/// Opening a long session cannot be pinned in one shot: the document grows while rows are
/// laid out, so the code keeps re-requesting until the position stops moving. The decision
/// is pure geometry, which is why it lives here — the view layer only supplies samples.
public struct ScrollSettle: Sendable {
    public enum Step: Equatable, Sendable {
        /// Ask for another scroll, the end has not been reached yet.
        case scrollAgain
        /// The transcript sits at its end and the height stopped changing.
        case finished
        /// The pointer/scroll moved up between samples: leave the user alone.
        case abandonScrolledUp
        /// Neither the position nor the height changed: poking the layout again would
        /// only keep the main thread busy.
        case abandonNoProgress
    }

    private let maxAttempts: Int
    private let stableChecksRequired: Int
    private let bottomTolerance: CGFloat
    private let scrollUpTolerance: CGFloat

    private var attempts = 0
    private var stableChecks = 0
    private var previousOrigin: CGFloat?
    private var previousMaxY: CGFloat?

    public init(
        maxAttempts: Int = 20,
        stableChecksRequired: Int = 3,
        bottomTolerance: CGFloat = 40,
        scrollUpTolerance: CGFloat = 8
    ) {
        self.maxAttempts = maxAttempts
        self.stableChecksRequired = stableChecksRequired
        self.bottomTolerance = bottomTolerance
        self.scrollUpTolerance = scrollUpTolerance
    }

    /// True when the clip is close enough to the end to count as "at the bottom".
    /// The tolerance covers the content's bottom padding: `scrollTo` anchors a sentinel,
    /// not the document edge, so it legitimately stops a few points short.
    public static func isAtBottom(origin: CGFloat, maxY: CGFloat, tolerance: CGFloat = 40) -> Bool {
        origin >= maxY - tolerance
    }

    public mutating func next(origin: CGFloat, maxY: CGFloat) -> Step {
        defer {
            previousOrigin = origin
            previousMaxY = maxY
        }
        attempts += 1
        if attempts > maxAttempts { return .abandonNoProgress }

        let heightSettled = previousMaxY.map { abs(maxY - $0) < 1 } ?? false
        if heightSettled, Self.isAtBottom(origin: origin, maxY: maxY, tolerance: bottomTolerance) {
            stableChecks += 1
            return stableChecks >= stableChecksRequired ? .finished : .scrollAgain
        }

        stableChecks = 0
        if let previousOrigin {
            if origin < previousOrigin - scrollUpTolerance { return .abandonScrolledUp }
            if abs(origin - previousOrigin) < 1, heightSettled { return .abandonNoProgress }
        }
        return .scrollAgain
    }
}
