import CoreGraphics
import Testing
@testable import PiDeskCore

@Suite("scroll settle")
struct ScrollSettleTests {
    @Test("keeps asking until the position is at the end and the height is stable")
    func settles() {
        var settle = ScrollSettle(stableChecksRequired: 3)
        #expect(settle.next(origin: 100, maxY: 1000) == .scrollAgain)   // first sample
        #expect(settle.next(origin: 2000, maxY: 2000) == .scrollAgain)  // moved, not settled yet
        #expect(settle.next(origin: 2000, maxY: 2000) == .scrollAgain)  // 1 stable check
        #expect(settle.next(origin: 2000, maxY: 2000) == .scrollAgain)  // 2
        #expect(settle.next(origin: 2000, maxY: 2000) == .finished)     // 3 → done
    }

    @Test("a document that keeps growing is never called finished")
    func growing() {
        var settle = ScrollSettle(stableChecksRequired: 2)
        #expect(settle.next(origin: 100, maxY: 200) == .scrollAgain)
        #expect(settle.next(origin: 200, maxY: 400) == .scrollAgain)
        #expect(settle.next(origin: 400, maxY: 800) == .scrollAgain)
        #expect(settle.next(origin: 800, maxY: 1600) == .scrollAgain)
    }

    @Test("stops as soon as the user scrolls up")
    func userScrolledUp() {
        var settle = ScrollSettle()
        _ = settle.next(origin: 900, maxY: 2000)
        #expect(settle.next(origin: 400, maxY: 2000) == .abandonScrolledUp)
    }

    @Test("stops when nothing moves — more requests would only cost layout passes")
    func noProgress() {
        var settle = ScrollSettle()
        _ = settle.next(origin: 500, maxY: 5000)
        #expect(settle.next(origin: 500, maxY: 5000) == .abandonNoProgress)
    }

    @Test("gives up after the attempt budget")
    func budget() {
        var settle = ScrollSettle(maxAttempts: 3)
        var step = ScrollSettle.Step.scrollAgain
        var tries = 0
        while step == .scrollAgain, tries < 10 {
            tries += 1
            step = settle.next(origin: CGFloat(tries * 10), maxY: CGFloat(tries * 10 + 500))
        }
        #expect(tries <= 4)
        #expect(step != .finished)
    }

    @Test("the bottom tolerance covers the content padding")
    func bottomTolerance() {
        #expect(ScrollSettle.isAtBottom(origin: 660, maxY: 700))
        #expect(ScrollSettle.isAtBottom(origin: 700, maxY: 700))
        #expect(!ScrollSettle.isAtBottom(origin: 600, maxY: 700))
        #expect(ScrollSettle.isAtBottom(origin: 660, maxY: 700, tolerance: 5) == false)
    }
}
