import Foundation
import Testing
@testable import PiDeskCore

@Suite("extension UI parsing")
struct ExtensionUITests {
    @Test("select carries title, options and timeout")
    func parsesSelect() {
        let event: JsonObject = [
            "type": "extension_ui_request",
            "id": "uuid-1",
            "method": "select",
            "title": "Allow dangerous command?",
            "options": ["Allow", "Block"],
            "timeout": 10_000,
        ]
        guard case let .dialog(dialog)? = ExtensionUIParser.parse(event)?.outcome else {
            Issue.record("expected a dialog")
            return
        }
        #expect(dialog.id == "uuid-1")
        #expect(dialog.title == "Allow dangerous command?")
        #expect(dialog.timeoutMs == 10_000)
        #expect(dialog.kind == .select(options: ["Allow", "Block"]))
    }

    @Test("confirm, input and editor shapes")
    func parsesOtherDialogs() {
        let confirm: JsonObject = ["id": "c", "method": "confirm", "title": "Clear session?", "message": "All messages will be lost."]
        if case let .dialog(dialog)? = ExtensionUIParser.parse(confirm)?.outcome {
            #expect(dialog.kind == .confirm)
            #expect(dialog.message == "All messages will be lost.")
        } else {
            Issue.record("confirm not parsed")
        }

        let input: JsonObject = ["id": "i", "method": "input", "title": "Enter", "placeholder": "type…", "prefill": "abc"]
        if case let .dialog(dialog)? = ExtensionUIParser.parse(input)?.outcome {
            #expect(dialog.kind == .input(placeholder: "type…", prefill: "abc"))
            #expect(ExtensionUIRequestDefaults.initialText(for: dialog) == "abc")
        } else {
            Issue.record("input not parsed")
        }

        let editor: JsonObject = ["id": "e", "method": "editor", "title": "Edit", "prefill": "line1\nline2"]
        if case let .dialog(dialog)? = ExtensionUIParser.parse(editor)?.outcome {
            #expect(dialog.kind == .editor(prefill: "line1\nline2"))
            #expect(ExtensionUIRequestDefaults.initialText(for: dialog) == "line1\nline2")
        } else {
            Issue.record("editor not parsed")
        }
    }

    @Test("fire-and-forget methods")
    func parsesFireAndForget() {
        let notify: JsonObject = ["id": "n", "method": "notify", "message": "Command blocked", "notifyType": "warning"]
        #expect(ExtensionUIParser.parse(notify)?.outcome == .notify(message: "Command blocked", level: "warning"))

        let status: JsonObject = ["id": "s", "method": "setStatus", "statusKey": "cache", "statusText": "42%"]
        #expect(ExtensionUIParser.parse(status)?.outcome == .status(key: "cache", text: "42%"))

        let title: JsonObject = ["id": "t", "method": "setTitle", "title": "reviewing"]
        #expect(ExtensionUIParser.parse(title)?.outcome == .title("reviewing"))

        let editorText: JsonObject = ["id": "et", "method": "set_editor_text", "text": "half-written"]
        #expect(ExtensionUIParser.parse(editorText)?.outcome == .editorText("half-written"))
    }

    @Test("unknown methods are reported so the client can decline them")
    func unknownMethod() {
        let event: JsonObject = ["id": "x", "method": "setComponent", "title": "widget"]
        #expect(ExtensionUIParser.parse(event)?.outcome == .unsupported(method: "setComponent"))
        #expect(ExtensionUIParser.parse(["method": "select"]) == nil)
    }
}

@Suite("file preview")
struct FilePreviewTests {
    private func write(_ contents: String, name: String = "preview.txt") throws -> String {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(UUID().uuidString)-\(name)")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    @Test("text files are read with a truncation flag")
    func readsText() throws {
        let path = try write("hello\nworld\n")
        defer { try? FileManager.default.removeItem(atPath: path) }
        let preview = FilePreview.load(path: path)
        #expect(preview.text == "hello\nworld\n")
        #expect(!preview.truncated)
        #expect(preview.error == nil)
    }

    @Test("large files are truncated")
    func truncates() throws {
        let path = try write(String(repeating: "a", count: 5000))
        defer { try? FileManager.default.removeItem(atPath: path) }
        let preview = FilePreview.load(path: path, byteLimit: 1000)
        #expect(preview.text.count == 1000)
        #expect(preview.truncated)
    }

    @Test("binary files are detected, missing files report an error")
    func binaryAndMissing() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(UUID().uuidString).bin")
        try Data([0x00, 0x01, 0x02, 0xFF]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(FilePreview.load(path: url.path).isBinary)

        let missing = FilePreview.load(path: "/definitely/missing/file.txt")
        #expect(missing.error == "File not found")
    }

    @Test("directories list their entries")
    func listsDirectory() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try "y".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }

        let preview = FilePreview.load(path: dir.path)
        #expect(preview.text.split(separator: "\n") == ["a.txt", "b.txt"])
    }
}

@Suite("extension widgets")
struct ExtensionWidgetTests {
    @Test("setWidget carries key, lines and placement")
    func parsesWidget() {
        let event: JsonObject = [
            "id": "w1",
            "method": "setWidget",
            "widgetKey": "pi-subagents",
            "widgetLines": ["--- Fleet ---", "run-0 running"],
            "widgetPlacement": "belowEditor",
        ]
        #expect(
            ExtensionUIParser.parse(event)?.outcome
                == .widget(ExtensionWidget(key: "pi-subagents", lines: ["--- Fleet ---", "run-0 running"], placement: .belowEditor))
        )
    }

    @Test("missing placement defaults to above the editor")
    func defaultsPlacement() {
        let event: JsonObject = ["id": "w2", "method": "setWidget", "widgetKey": "k", "widgetLines": ["x"]]
        guard case let .widget(widget)? = ExtensionUIParser.parse(event)?.outcome else {
            Issue.record("expected a widget")
            return
        }
        #expect(widget.placement == .aboveEditor)
    }

    @Test("empty lines mean clear")
    func clearingWidget() {
        let event: JsonObject = ["id": "w3", "method": "setWidget", "widgetKey": "k", "widgetLines": []]
        guard case let .widget(widget)? = ExtensionUIParser.parse(event)?.outcome else {
            Issue.record("expected a widget")
            return
        }
        #expect(widget.lines.isEmpty)
    }

    @Test("non-string lines are dropped and the block is capped")
    func capsAndFilters() {
        let many = (0..<100).map { "line \($0)" } + [NSNumber(value: 42)] as [Any]
        let event: JsonObject = ["id": "w4", "method": "setWidget", "widgetKey": "k", "widgetLines": many]
        guard case let .widget(widget)? = ExtensionUIParser.parse(event)?.outcome else {
            Issue.record("expected a widget")
            return
        }
        #expect(widget.lines.count == 100)
        let capped = widget.capped(to: 40)
        #expect(capped.lines.count == 40)
        #expect(capped.lines.first == "line 0")
        #expect(capped.key == "k")
    }
}
