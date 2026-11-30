import Foundation
import Testing
@testable import PiDeskCore

@Suite("attachments")
struct AttachmentTests {
    private func tempFile(name: String, contents: Data) throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pidesk-attach-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try contents.write(to: url)
        return url
    }

    @Test("images become base64 attachments")
    func loadsImage() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01])
        let url = try tempFile(name: "shot.PNG", contents: png)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        guard case let .image(image) = AttachmentLoader.load(url: url) else {
            Issue.record("expected an image attachment")
            return
        }
        #expect(image.mimeType == "image/png")
        #expect(image.base64 == png.base64EncodedString())
        #expect(image.byteCount == png.count)
        #expect(image.payload["mimeType"] as? String == "image/png")
        #expect(image.payload["type"] as? String == "image")
    }

    @Test("non-images become @path references")
    func loadsTextFile() throws {
        let url = try tempFile(name: "notes.md", contents: Data("# hi".utf8))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        guard case let .file(file) = AttachmentLoader.load(url: url) else {
            Issue.record("expected a file reference")
            return
        }
        #expect(file.name == "notes.md")
        #expect(file.reference == "@\(url.path)")
    }

    @Test("directories are referenced, missing files are rejected")
    func directoriesAndMissing() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        guard case .file = AttachmentLoader.load(url: dir) else {
            Issue.record("expected a directory reference")
            return
        }
        guard case .rejected = AttachmentLoader.load(url: dir.appendingPathComponent("nope.txt")) else {
            Issue.record("expected a rejection")
            return
        }
    }

    @Test("oversized images are rejected")
    func rejectsHugeImages() throws {
        let url = try tempFile(name: "big.png", contents: Data(repeating: 0, count: AttachmentLoader.maxImageBytes + 1))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        guard case .rejected = AttachmentLoader.load(url: url) else {
            Issue.record("expected a rejection")
            return
        }
    }

    @Test("prompt text puts file references first")
    func composesPrompt() {
        let files = [PromptFileRef(path: "/tmp/a.txt"), PromptFileRef(path: "/tmp/b.log")]
        let expected = "@" + "/tmp/a.txt\n@" + "/tmp/b.log\nsummarise these"
        #expect(AttachmentLoader.composePrompt(text: "summarise these", files: files) == expected)
        #expect(AttachmentLoader.composePrompt(text: " just text ", files: []) == " just text ")
        #expect(AttachmentLoader.composePrompt(text: "", files: [PromptFileRef(path: "/tmp/a.txt")]) == "@/tmp/a.txt")
    }
}
