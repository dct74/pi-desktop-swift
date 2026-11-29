import Foundation

/// Locates the `pi` CLI. Mirrors the discovery order the Tauri build used:
/// explicit env overrides, then PATH, then the usual install prefixes.
public struct PiBinary: Equatable, Sendable {
    /// The path to execute. Keep the shim (`/opt/homebrew/bin/pi`) rather than
    /// its symlink target: the shim carries a `#!/usr/bin/env node` shebang and
    /// only works while node is reachable on PATH.
    public let url: URL
    /// Symlink target, for diagnostics only.
    public let resolvedURL: URL
    public let source: String

    public init(url: URL, resolvedURL: URL? = nil, source: String) {
        self.url = url
        self.resolvedURL = resolvedURL ?? url.resolvingSymlinksInPath()
        self.source = source
    }

    public var isNodeScript: Bool {
        ["js", "mjs", "cjs"].contains(resolvedURL.pathExtension.lowercased())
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
        let resolved = url.resolvingSymlinksInPath()
        guard FileManager.default.isExecutableFile(atPath: url.path)
            || FileManager.default.isExecutableFile(atPath: resolved.path)
        else { return nil }
        return PiBinary(url: url, resolvedURL: resolved, source: source)
    }

    /// Directories that must be on the child process PATH: a Finder-launched app
    /// inherits almost nothing, and `pi`'s shebang needs node.
    public static func childPath(prepending directories: [String]) -> String {
        let inherited = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        var seen = Set<String>()
        var result: [String] = []
        for directory in directories + searchDirectories(env: ProcessInfo.processInfo.environment) + inherited {
            guard !directory.isEmpty, seen.insert(directory).inserted else { continue }
            result.append(directory)
        }
        return result.joined(separator: ":")
    }
}

extension PiDiscovery {
    /// Directory that contains the `node` executable, if any.
    public static func locateNode(prepending directories: [String]) -> URL? {
        for directory in directories + searchDirectories(env: ProcessInfo.processInfo.environment) {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent("node")
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}
