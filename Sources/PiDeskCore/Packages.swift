import Foundation

/// A pi package as listed in `~/.pi/agent/settings.json`.
public struct PiPackage: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable {
        case npm
        case git
        case local
        case unknown

        public var label: String {
            switch self {
            case .npm: return "npm"
            case .git: return "git"
            case .local: return "local"
            case .unknown: return "?"
            }
        }
    }

    /// The string pi stores, e.g. `npm:pi-notify` or `extensions/pi-open-tui-local`.
    public let source: String
    public let kind: Kind
    public let skills: [String]

    public var id: String { source }

    public init(source: String, kind: Kind? = nil, skills: [String] = []) {
        self.source = source
        self.kind = kind ?? PiPackage.classify(source)
        self.skills = skills
    }

    public var displayName: String {
        if source.hasPrefix("npm:") { return String(source.dropFirst(4)) }
        if source.hasPrefix("git:") { return String(source.dropFirst(4)) }
        return (source as NSString).lastPathComponent
    }

    public static func classify(_ source: String) -> Kind {
        let trimmed = source.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("npm:") { return .npm }
        if trimmed.hasPrefix("git:") { return .git }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix(".") || trimmed.hasPrefix("~") { return .local }
        // Relative paths without a scheme are local checkouts too.
        if trimmed.contains("/") && !trimmed.contains("://") { return .local }
        return .unknown
    }
}

public enum PackageCatalog {
    /// Reads the `packages` array from a pi settings file. Entries are either a
    /// plain source string or `{source, skills}`.
    public static func load(settingsURL: URL) -> [PiPackage] {
        guard let data = try? Data(contentsOf: settingsURL),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let raw = object["packages"] as? [Any]
        else {
            return []
        }
        return parse(raw)
    }

    public static func parse(_ raw: [Any]) -> [PiPackage] {
        var seen = Set<String>()
        var packages: [PiPackage] = []
        for entry in raw {
            var source: String?
            var skills: [String] = []
            if let string = entry as? String {
                source = string
            } else if let object = entry as? [String: Any] {
                source = object["source"] as? String
                skills = (object["skills"] as? [Any])?.compactMap { $0 as? String } ?? []
            }
            guard let source, !source.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            guard seen.insert(source).inserted else { continue }
            packages.append(PiPackage(source: source, skills: skills))
        }
        return packages
    }

    /// Parses `pi list` output — packaged sources followed by their resolved path.
    public static func parseListOutput(_ text: String) -> [PiPackage] {
        var packages: [PiPackage] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            guard line.hasPrefix("  "), !line.hasPrefix("    ") else { continue }
            var source = line.trimmingCharacters(in: .whitespaces)
            if source.hasPrefix("User packages:") || source.hasPrefix("Project packages:") { continue }
            if source.hasSuffix("(filtered)") {
                source = String(source.dropLast("(filtered)".count)).trimmingCharacters(in: .whitespaces)
            }
            guard !source.isEmpty else { continue }
            packages.append(PiPackage(source: source))
        }
        return packages
    }

    public static func settingsURL(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let agentDir: String
        if let override = env["PI_CODING_AGENT_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            agentDir = (override as NSString).expandingTildeInPath
        } else {
            agentDir = "\((env["HOME"] ?? NSHomeDirectory()))/.pi/agent"
        }
        return URL(fileURLWithPath: agentDir).appendingPathComponent("settings.json")
    }
}
