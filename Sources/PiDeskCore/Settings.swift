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
    public var fonts: FontSettings
    /// Width of the session column, persisted so a dragged divider survives a restart.
    public var sidebarWidth: Double

    public static let sidebarWidthRange: ClosedRange<Double> = 260...560
    public static let defaultSidebarWidth: Double = 380

    public static let `default` = AppPreferences(
        piPathOverride: nil,
        appearance: .system,
        terminalHeight: 220,
        fonts: .default,
        sidebarWidth: defaultSidebarWidth
    )

    public init(
        piPathOverride: String?,
        appearance: Appearance,
        terminalHeight: Double,
        fonts: FontSettings = .default,
        sidebarWidth: Double = AppPreferences.defaultSidebarWidth
    ) {
        self.piPathOverride = piPathOverride
        self.appearance = appearance
        self.terminalHeight = terminalHeight
        self.fonts = fonts
        self.sidebarWidth = AppPreferences.sidebarWidthRange.clamping(sidebarWidth)
    }
}

/// Small persisted settings store. Uses an injectable defaults suite so tests do
/// not touch the real preferences.
public final class SettingsStore {
    private enum Key {
        static let piPath = "pidesk.piPath"
        static let appearance = "pidesk.appearance"
        static let terminalHeight = "pidesk.terminalHeight"
        static let uiFontFamily = "pidesk.uiFontFamily"
        static let uiFontSize = "pidesk.uiFontSize"
        static let chatFontFamily = "pidesk.chatFontFamily"
        static let chatFontSize = "pidesk.chatFontSize"
        static let sidebarWidth = "pidesk.sidebarWidth"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> AppPreferences {
        let path = defaults.string(forKey: Key.piPath)?.trimmingCharacters(in: .whitespaces)
        let appearance = defaults.string(forKey: Key.appearance).flatMap(AppPreferences.Appearance.init(rawValue:)) ?? .system
        // Clamped here as well as on save: a value written by an older build, a synced
        // defaults file or `defaults write` would otherwise give a negative dock height or
        // a 16x UI, with no way back through the settings sheet.
        let height = (defaults.object(forKey: Key.terminalHeight) as? Double ?? AppPreferences.default.terminalHeight)
            .clamped(to: 120...420)
        let fonts = FontSettings(
            uiFamily: defaults.string(forKey: Key.uiFontFamily),
            uiSize: (defaults.object(forKey: Key.uiFontSize) as? Double ?? FontSettings.default.uiSize).clamped(to: 9...20),
            chatFamily: defaults.string(forKey: Key.chatFontFamily),
            chatSize: (defaults.object(forKey: Key.chatFontSize) as? Double ?? FontSettings.default.chatSize).clamped(to: 9...20)
        )
        return AppPreferences(
            piPathOverride: (path?.isEmpty ?? true) ? nil : path,
            appearance: appearance,
            terminalHeight: height,
            fonts: fonts,
            sidebarWidth: defaults.object(forKey: Key.sidebarWidth) as? Double ?? AppPreferences.defaultSidebarWidth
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

        func saveFamily(_ family: String?, _ key: String) {
            if let family, !family.isEmpty, family != FontSettings.systemFamilyLabel {
                defaults.set(family, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        saveFamily(preferences.fonts.uiFamily, Key.uiFontFamily)
        saveFamily(preferences.fonts.chatFamily, Key.chatFontFamily)
        defaults.set(preferences.fonts.uiSize, forKey: Key.uiFontSize)
        defaults.set(preferences.fonts.chatSize, forKey: Key.chatFontSize)
        defaults.set(preferences.sidebarWidth, forKey: Key.sidebarWidth)
    }
}

extension ClosedRange where Bound == Double {
    public func clamping(_ value: Double) -> Double {
        Swift.min(Swift.max(value, lowerBound), upperBound)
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
