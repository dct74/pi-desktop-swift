import Foundation
import Testing
@testable import PiDeskCore

@Suite("timeline folding")
struct TimelineTests {
    private func assistant(_ id: String, text: String = "", calls: [(String, String, String)] = []) -> ChatMessage {
        ChatMessage(
            id: id,
            role: .assistant,
            text: text,
            toolCalls: calls.map { ToolCallSummary(id: $0.0, name: $0.1, arguments: $0.2) }
        )
    }

    private func toolResult(_ id: String, callId: String, text: String, isError: Bool = false) -> ChatMessage {
        ChatMessage(id: id, role: .toolResult, text: text, toolName: "bash", toolCallId: callId, isError: isError)
    }

    @Test("consecutive tool calls fold into one workflow with results attached")
    func foldsToolRuns() {
        let rows = TimelineBuilder.build([
            ChatMessage(id: "u1", role: .user, text: "list files"),
            assistant("a1", calls: [("c1", "bash", #"{"command":"ls"}"#)]),
            toolResult("r1", callId: "c1", text: "a.txt"),
            assistant("a2", calls: [("c2", "read", #"{"path":"a.txt"}"#)]),
            toolResult("r2", callId: "c2", text: "contents", isError: true),
            assistant("a3", text: "done"),
        ])

        // The closing "done" text belongs to the card, so: user row + workflow row.
        #expect(rows.count == 2)
        guard case let .workflow(workflow) = rows[1] else {
            Issue.record("expected a workflow row, got \(rows[1])")
            return
        }
        #expect(workflow.calls.count == 2)
        #expect(workflow.calls[0].result == "a.txt")
        #expect(workflow.calls[1].result == "contents")
        #expect(workflow.calls[1].isError)
        #expect(workflow.isError)
        #expect(workflow.finalText == "done")
    }

    @Test("assistant text without tools stays a plain message")
    func plainAssistantMessage() {
        let rows = TimelineBuilder.build([
            ChatMessage(id: "u1", role: .user, text: "hi"),
            assistant("a1", text: "hello"),
        ])
        #expect(rows.count == 2)
        if case .message = rows[1] {} else { Issue.record("expected a message row") }
    }

    @Test("an orphan tool result becomes its own row")
    func orphanToolResult() {
        let rows = TimelineBuilder.build([toolResult("r1", callId: "missing", text: "stray")])
        #expect(rows.count == 1)
        if case .message = rows[0] {} else { Issue.record("expected a message row") }
    }

    @Test("a new user turn closes the running workflow")
    func userTurnFlushesWorkflow() {
        let rows = TimelineBuilder.build([
            assistant("a1", calls: [("c1", "bash", "{}")]),
            ChatMessage(id: "u2", role: .user, text: "next"),
            assistant("a2", calls: [("c2", "bash", "{}")]),
        ])
        #expect(rows.count == 3)
        if case .workflow = rows[0] {} else { Issue.record("expected workflow first") }
        if case .message = rows[1] {} else { Issue.record("expected user message second") }
        if case .workflow = rows[2] {} else { Issue.record("expected workflow third") }
    }

    @Test("argument preview prefers the interesting key")
    func argumentPreview() {
        let call = ToolCallEntry(id: "c", name: "bash", arguments: #"{"timeout":10,"command":"npm test"}"#)
        #expect(call.argumentPreview == "npm test")
        let pathCall = ToolCallEntry(id: "c2", name: "read", arguments: #"{"path":"/tmp/x.txt"}"#)
        #expect(pathCall.argumentPreview == "/tmp/x.txt")
    }
}

@Suite("markdown splitting")
struct MarkdownSplitterTests {
    @Test("splits prose and fenced code")
    func splitsBlocks() {
        let text = """
        Here is the fix:

        ```swift
        let x = 1
        ```

        That should do it.
        """
        let blocks = MarkdownSplitter.split(text)
        #expect(blocks.count == 3)
        guard case let .prose(intro) = blocks[0] else { Issue.record("expected prose"); return }
        #expect(intro.contains("Here is the fix"))
        guard case let .code(language, code) = blocks[1] else { Issue.record("expected code"); return }
        #expect(language == "swift")
        #expect(code == "let x = 1")
        guard case let .prose(outro) = blocks[2] else { Issue.record("expected prose"); return }
        #expect(outro.contains("That should do it"))
    }

    @Test("plain text is a single prose block")
    func plainText() {
        #expect(MarkdownSplitter.split("hello") == [.prose("hello")])
        #expect(MarkdownSplitter.split("").isEmpty)
    }

    @Test("an unterminated fence still renders as code")
    func unterminatedFence() {
        let blocks = MarkdownSplitter.split("intro\n```bash\nls -la")
        #expect(blocks.count == 2)
        guard case let .code(language, code) = blocks[1] else { Issue.record("expected code"); return }
        #expect(language == "bash")
        #expect(code == "ls -la")
    }
}

@Suite("code highlighting")
struct HighlighterTests {
    private func kinds(_ code: String, _ language: String) -> [(String, HighlightKind)] {
        let ns = code as NSString
        return CodeHighlighter.spans(in: code, language: language).map { span in
            (ns.substring(with: span.range), span.kind)
        }
    }

    @Test("swift keywords and strings are highlighted")
    func swiftTokens() {
        let tokens = kinds(#"let name = "pi""#, "swift")
        #expect(tokens.contains { $0.0 == "let" && $0.1 == .keyword })
        #expect(tokens.contains { $0.0 == #""pi""# && $0.1 == .string })
    }

    @Test("line comments win over keywords")
    func commentWins() {
        let tokens = kinds("# let this is a comment", "bash")
        #expect(tokens.contains { $0.0.hasPrefix("# let this") && $0.1 == .comment })
    }

    @Test("numbers are detected")
    func numbers() {
        let tokens = kinds("const x = 42;", "typescript")
        #expect(tokens.contains { $0.0 == "42" && $0.1 == .number })
    }

    @Test("unknown language falls back to the default rule set")
    func unknownLanguage() {
        #expect(kinds("plain words here", "brainfuck").isEmpty)
    }
}

@Suite("markdown block parsing")
struct MarkdownBlockTests {
    @Test("headings are recognised with their level")
    func headings() {
        let blocks = MarkdownSplitter.split("# Title\n\n## Section\n\ntext")
        #expect(blocks.contains(.heading(level: 1, text: "Title")))
        #expect(blocks.contains(.heading(level: 2, text: "Section")))
        #expect(blocks.contains(.prose("text")))
        #expect(MarkdownSplitter.parseHeading("#nospace") == nil)
        #expect(MarkdownSplitter.parseHeading("####### seven") == nil)
    }

    @Test("bullets and numbered items")
    func lists() {
        let bullet = MarkdownSplitter.bulletLines("- one\n- two\n  - nested")
        #expect(bullet == [.bullet("one"), .bullet("two"), .bullet("nested")])

        let numbered = MarkdownSplitter.split("1. first\n2. second\n10) tenth")
        #expect(numbered == [.numbered(marker: "1", text: "first"), .numbered(marker: "2", text: "second"), .numbered(marker: "10", text: "tenth")])
    }

    @Test("quotes and paragraphs")
    func quotes() {
        #expect(MarkdownSplitter.parseQuote("> quoted") == .quote("quoted"))
        #expect(MarkdownSplitter.parseQuote("> ") == nil)
        #expect(MarkdownSplitter.split("para one\nstill same para\n\nnew para") == [.prose("para one\nstill same para"), .prose("new para")])
    }

    @Test("code fences still win over other block syntax")
    func codeWins() {
        let blocks = MarkdownSplitter.split("```bash\n# not a heading\n- not a bullet\n```")
        #expect(blocks == [.code(language: "bash", text: "# not a heading\n- not a bullet")])
    }
}

@Suite("markdown tables")
struct MarkdownTableTests {
    @Test("header, separator and rows are parsed")
    func parsesTable() {
        let text = """
        Results:

        | Name | Value |
        | --- | ---: |
        | alpha | 1 |
        | beta | 2 |

        done
        """
        let blocks = MarkdownSplitter.split(text)
        #expect(blocks.count == 3)
        guard case let .table(header, rows) = blocks[1] else {
            Issue.record("expected a table, got \(blocks[1])")
            return
        }
        #expect(header == ["Name", "Value"])
        #expect(rows == [["alpha", "1"], ["beta", "2"]])
    }

    @Test("cells are trimmed and short rows are padded")
    func padsRows() {
        let blocks = MarkdownSplitter.split("| a | b |\n| --- | --- |\n| 1 |\n| x | y | z |")
        guard case let .table(header, rows) = blocks.first else {
            Issue.record("expected a table")
            return
        }
        #expect(header == ["a", "b"])
        #expect(rows == [["1", ""], ["x", "y"]])
    }

    @Test("a table without a separator stays prose")
    func needsSeparator() {
        let blocks = MarkdownSplitter.split("| a | b |\n| c | d |")
        #expect(blocks == [.prose("| a | b |\n| c | d |")])
    }

    @Test("alignment markers are accepted in the separator")
    func alignmentMarkers() {
        #expect(MarkdownSplitter.isSeparatorRow("|:---|---:|:---:|"))
        #expect(!MarkdownSplitter.isSeparatorRow("| a | b |"))
        let blocks = MarkdownSplitter.split("| l | c |\n|:--|:-:|\n| 1 | 2 |")
        #expect(blocks == [.table(header: ["l", "c"], rows: [["1", "2"]])])
    }
}
