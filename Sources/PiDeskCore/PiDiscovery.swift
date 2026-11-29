import Foundation

/// Locates the `pi` CLI. Mirrors the discovery order the Tauri build used:
/// explicit env overrides, then PATH, then the usual install prefixes.
public struct PiBinary: Equatable, Sendable {
    public let url: URL
    public let source: String

    public init(url: URL, source: String) {
        self.url = url
        self.source = source
    }
}

public enum PiDiscovery {
    public static let envOverrideKeys = ["PI_DESKTOP_PI_PATH", "PI_CLI_PATH"]

    public static func locate(
        env: [String: String] = ProcessInfo.processInfo.environment,
        includeFallbackDirectories: Bool = true
    ) -> PiBinary? {
        for key in envOverrideKeys {
            guard let raw = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                continue
            }
            let expanded = (raw as NSString).expandingTildeInPath
            if let binary = check(URL(fileURLWithPath: expanded) as URL, source: "env:\(key)") {
                return binary
            }
        }

        for directory in searchDirectories(env: env, includeFallbacks: includeFallbackDirectories) {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent("pi")
            if let binary = check(candidate, source: "PATH:\(directory)") {
                return binary
            }
        }

        return nil
    }

    static func searchDirectories(env: [String: String], includeFallbacks: Bool = true) -> [String] {
        var directories: [String] = []
        var seen = Set<String>()

        func add(_ path: String) {
            let normalized = path.trimmingCharacters(in: .whitespaces)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { return }
            directories.append(normalized)
        }

        for entry in (env["PATH"] ?? "").split(separator: ":") {
            add(String(entry))
        }

        guard includeFallbacks else { return directories }

        let home = env["HOME"] ?? NSHomeDirectory()
        for relative in [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.local/bin",
            "\(home)/.bun/bin",
        ] {
            add(relative)
        }

        return directories
    }

    static func check(_ url: URL, source: String) -> PiBinary? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return nil
        }
        // Resolve the npm shim so the reported path is the real entry point.
        let resolved = url.resolvingSymlinksInPath()
        guard FileManager.default.isExecutableFile(atPath: resolved.path) else { return nil }
        return PiBinary(url: resolved, source: source)
    }
}
