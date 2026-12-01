import Foundation
import UniformTypeIdentifiers

/// An image queued in the composer. pi takes base64 image content in `prompt`.
public struct PromptImage: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let mimeType: String
    public let base64: String
    public let byteCount: Int
    /// Original bytes, for the thumbnail in the composer.
    public let previewData: Data?

    public init(id: String = UUID().uuidString, name: String, mimeType: String, base64: String, byteCount: Int, previewData: Data?) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.base64 = base64
        self.byteCount = byteCount
        self.previewData = previewData
    }

    /// RPC wire format (`ImageContent`).
    public var payload: [String: Any] {
        ["type": "image", "data": base64, "mimeType": mimeType]
    }
}

/// A non-image file. pi reads files through its own tools, so the reference is
/// appended to the prompt as `@path` — the same text the TUI's `@` completion
/// produces.
public struct PromptFileRef: Identifiable, Sendable, Equatable {
    public let id: String
    public let path: String

    public init(id: String = UUID().uuidString, path: String) {
        self.id = id
        self.path = path
    }

    public var name: String { (path as NSString).lastPathComponent }
    public var reference: String { "@\(path)" }
}

public enum AttachmentLoader {
    public static let maxImageBytes = 10 * 1024 * 1024

    public enum Outcome: Sendable {
        case image(PromptImage)
        case file(PromptFileRef)
        case rejected(String)
    }

    /// Classifies a dropped or picked file: images become base64 attachments,
    /// everything else becomes an `@path` reference.
    public static func load(url: URL) -> Outcome {
        let path = url.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return .rejected("\(url.lastPathComponent): file not found")
        }
        if isDirectory.boolValue {
            return .file(PromptFileRef(path: path))
        }

        guard let mimeType = imageMimeType(for: url) else {
            return .file(PromptFileRef(path: path))
        }

        // Check the size before reading: a mis-dropped 1.5 GB picture would otherwise be
        // loaded, base64-encoded and only then rejected.
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard fileSize <= maxImageBytes else {
            return .rejected("\(url.lastPathComponent): larger than \(maxImageBytes / 1024 / 1024) MB")
        }
        guard let data = try? Data(contentsOf: url) else {
            return .rejected("\(url.lastPathComponent): could not be read")
        }
        return .image(
            PromptImage(
                name: url.lastPathComponent,
                mimeType: mimeType,
                base64: data.base64EncodedString(),
                byteCount: data.count,
                previewData: data
            )
        )
    }

    public static func load(urls: [URL]) -> [Outcome] {
        urls.map(load)
    }

    public static func imageMimeType(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        default: return nil
        }
    }

    /// Prompt text with file references prepended, e.g. `@/tmp/a.txt\n@/tmp/b.png`.
    public static func composePrompt(text: String, files: [PromptFileRef]) -> String {
        let refs = files.map(\.reference).filter { !$0.isEmpty }
        guard !refs.isEmpty else { return text }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (refs + (trimmed.isEmpty ? [] : [trimmed])).joined(separator: "\n")
    }
}
