import Foundation
import Testing
@testable import PiDeskCore

@Suite("highlighter cost")
struct HighlighterCostTests {
    @Test("a large block highlights without quadratic copying")
    func largeBlock() {
        // 200 KB of plain text: the old tokenizer copied the whole remainder of the block at
        // every character, so this took minutes instead of milliseconds.
        let body = String(repeating: "let value = 12345 // note\n", count: 8_000)
        let started = Date()
        let spans = CodeHighlighter.spans(in: body, language: "swift")
        let elapsed = Date().timeIntervalSince(started)

        #expect(!spans.isEmpty)
        #expect(elapsed < 2.0, "took \(Int(elapsed * 1000)) ms for \(body.count) characters")
    }

    @Test("comments, strings and block comments are still found")
    func stillCorrect() {
        let spans = CodeHighlighter.spans(in: "let a = \"x\" // tail\n/* block */", language: "swift")
        let kinds = Set(spans.map(\.kind))
        #expect(kinds.contains(.comment))
        #expect(kinds.contains(.string))
    }
}
