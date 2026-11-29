import Foundation

/// Read-only file preview used by the tool-call cards.
public struct FilePreview: Identifiable, Sendable, Equatable {
    public let id: String
    public let path: String
    public let text: String
    public let truncated: Bool
    public let isBinary: Bool
    public let error: String?

    public static let byteLimit = 512 * 1024

    public static func load(path: String, byteLimit: Int = byteLimit) -> FilePreview {
        let id = path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return FilePreview(id: id, path: path, text: "", truncated: false, isBinary: false, error: "File not found")
        }
        if isDirectory.boolValue {
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            let listing = entries.sorted().prefix(500).joined(separator: "\n")
            return FilePreview(
                id: id,
                path: path,
                text: listing,
                truncated: entries.count > 500,
                isBinary: false,
                error: nil
            )
        }
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
            return FilePreview(id: id, path: path, text: "", truncated: false, isBinary: false, error: "Cannot open file")
        }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: byteLimit)) ?? Data()
        if data.contains(0) {
            return FilePreview(id: id, path: path, text: "", truncated: false, isBinary: true, error: nil)
        }
        let text = String(decoding: data, as: UTF8.self)
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        return FilePreview(
            id: id,
            path: path,
            text: text,
            truncated: (size ?? 0) > data.count,
            isBinary: false,
            error: nil
        )
    }
}
