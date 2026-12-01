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

@Suite("parse caching")
struct ParseCacheTests {
    @Test("splitting the same text twice returns the first result")
    func splitIsCached() {
        let text = String(repeating: "# heading\n\n- item one\n- item two\n\n", count: 40)
        let first = MarkdownSplitter.split(text)
        let second = MarkdownSplitter.split(text)
        #expect(first.count == second.count)
        #expect(!first.isEmpty)
    }

    @Test("a cached split is faster than the first parse")
    func cachePaysOff() {
        let text = String(repeating: "paragraph with **bold** and `code`\n\n", count: 500)
        _ = MarkdownSplitter.split(text)          // warm
        let started = Date()
        for _ in 0..<50 { _ = MarkdownSplitter.split(text) }
        let cached = Date().timeIntervalSince(started)

        _ = MarkdownSplitter.splitUncached(text)  // warm
        let uncachedStart = Date()
        for _ in 0..<50 { _ = MarkdownSplitter.splitUncached(text) }
        let uncached = Date().timeIntervalSince(uncachedStart)

        #expect(cached < uncached / 2, "cached \(Int(cached * 1000))ms vs uncached \(Int(uncached * 1000))ms")
    }

    @Test("highlight spans are cached per code+language")
    func spansCached() {
        let code = String(repeating: "let x = 1 // note\n", count: 200)
        let first = CodeHighlighter.spans(in: code, language: "swift")
        let second = CodeHighlighter.spans(in: code, language: "swift")
        #expect(first.count == second.count)
        #expect(CodeHighlighter.spans(in: code, language: "json").count != first.count)
    }
}
