import Foundation

public struct AppPreferences: Equatable, Sendable {
    public enum Appearance: String, Sendable, CaseIterable {
        case system
        case light
        case dark
    }

    public var piPathOverride: String?
    public var appearance: Appearance
    public var terminalHeight: Double

    public static let `default` = AppPreferences(
        piPathOverride: nil,
        appearance: .system,
        terminalHeight: 220
    )

    public init(piPathOverride: String?, appearance: Appearance, terminalHeight: Double) {
        self.piPathOverride = piPathOverride
        self.appearance = appearance
        self.terminalHeight = terminalHeight
    }
}

/// Small persisted settings store. Uses an injectable defaults suite so tests do
/// not touch the real preferences.
public final class SettingsStore {
    private enum Key {
        static let piPath = "pidesk.piPath"
        static let appearance = "pidesk.appearance"
        static let terminalHeight = "pidesk.terminalHeight"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> AppPreferences {
        let path = defaults.string(forKey: Key.piPath)?.trimmingCharacters(in: .whitespaces)
        let appearance = defaults.string(forKey: Key.appearance).flatMap(AppPreferences.Appearance.init(rawValue:)) ?? .system
        let height = defaults.object(forKey: Key.terminalHeight) as? Double ?? AppPreferences.default.terminalHeight
        return AppPreferences(
            piPathOverride: (path?.isEmpty ?? true) ? nil : path,
            appearance: appearance,
            terminalHeight: height
        )
    }

    public func save(_ preferences: AppPreferences) {
        if let path = preferences.piPathOverride?.trimmingCharacters(in: .whitespaces), !path.isEmpty {
            defaults.set(path, forKey: Key.piPath)
        } else {
            defaults.removeObject(forKey: Key.piPath)
        }
        defaults.set(preferences.appearance.rawValue, forKey: Key.appearance)
        defaults.set(preferences.terminalHeight, forKey: Key.terminalHeight)
    }
}

public enum VersionCompare {
    /// Parses `1.2.3`, `v1.2`, `1.2.3-beta.1` into comparable components.
    public static func components(_ raw: String) -> [Int]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let core = trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? String(trimmed.dropFirst()) : trimmed
        let numeric = core.split(separator: "-").first.map(String.init) ?? core
        let parts = numeric.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return nil }
        var result: [Int] = []
        for part in parts {
            guard let value = Int(part) else { return nil }
            result.append(value)
        }
        return result
    }

    /// True when `candidate` is newer than `current`.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let lhs = components(candidate), let rhs = components(current) else {
            return candidate.trimmingCharacters(in: .whitespaces) != current.trimmingCharacters(in: .whitespaces)
        }
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left > right }
        }
        return false
    }
}
