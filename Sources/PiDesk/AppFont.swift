import AppKit
import SwiftUI
import PiDeskCore

/// Resolves the user's font choices for the whole app.
///
/// The views hard-code sizes (12.5 for body text, 10.5 for chrome, …); a single
/// size setting scales all of them consistently, and a family setting is applied
/// on top. `AppStore` refreshes `current` whenever preferences change and the
/// published preferences trigger a re-render, so the views always read fresh
/// values.
enum AppFont {
    static var current: FontSettings = .default

    /// macOS HIG: 13 pt is the default size and **10 pt the minimum** readable one
    /// (typography → Ensuring legibility). Several views ask for 7–9.5 pt for chrome
    /// (chevrons, badges, status lines), so the resolved size never goes below this.
    static let minimumSize: CGFloat = 10

    private static func clamped(_ size: CGFloat) -> CGFloat {
        max(minimumSize, size)
    }

    // MARK: - Chrome

    static func ui(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        resolved(family: current.uiFamily, size: clamped(size) * current.uiScale, weight: weight)
    }

    // MARK: - Transcript

    static func chat(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        resolved(family: current.chatFamily, size: clamped(size) * current.chatScale, weight: weight)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if let family = current.chatFamily, family != FontSettings.systemFamilyLabel {
            return .custom(family, size: clamped(size) * current.chatScale).weight(weight)
        }
        return .system(size: clamped(size) * current.chatScale, weight: weight, design: .monospaced)
    }

    /// Terminal output keeps its monospaced look but follows the UI scale.
    static func terminalMono(_ size: CGFloat) -> Font {
        .system(size: clamped(size) * current.uiScale, design: .monospaced)
    }

    private static func resolved(family: String?, size: CGFloat, weight: Font.Weight) -> Font {
        guard let family, !family.isEmpty, family != FontSettings.systemFamilyLabel else {
            return .system(size: size, weight: weight)
        }
        return .custom(family, size: size).weight(weight)
    }

    /// Extra leading for transcript paragraphs; scales with the conversation size.
    static func chatLineSpacing(_ size: CGFloat) -> CGFloat {
        max(1, size * current.chatScale * 0.32)
    }

    /// Monospaced/code family used for AttributedString rendering (AppKit side).
    static func nsChatFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let scaled = clamped(size) * current.chatScale
        if let family = current.chatFamily, family != FontSettings.systemFamilyLabel,
           let font = NSFont(name: family, size: scaled) {
            return NSFontManager.shared.convert(font, toHaveTrait: weight == .bold ? .boldFontMask : [])
        }
        return NSFont.systemFont(ofSize: scaled, weight: weight)
    }
}
