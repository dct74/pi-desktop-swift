import AppKit
import Foundation

/// Font choices for the app chrome and the transcript.
public struct FontSettings: Equatable, Sendable {
    public var uiFamily: String?
    public var uiSize: Double
    public var chatFamily: String?
    public var chatSize: Double

    public static let `default` = FontSettings(
        uiFamily: nil,
        uiSize: 12.5,
        chatFamily: nil,
        chatSize: 12.5
    )

    /// Names that mean "system font" rather than a concrete family.
    public static let systemFamilyLabel = "System"

    public init(uiFamily: String?, uiSize: Double, chatFamily: String?, chatSize: Double) {
        self.uiFamily = uiFamily
        self.uiSize = uiSize
        self.chatFamily = chatFamily
        self.chatSize = chatSize
    }

    /// Scale applied to every hard-coded size in the views, so a single size
    /// setting moves the whole UI consistently.
    public var uiScale: Double { max(0.6, uiSize / FontSettings.default.uiSize) }
    public var chatScale: Double { max(0.6, chatSize / FontSettings.default.chatSize) }
}

extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

public enum FontCatalog {
    /// Families installed on this machine, sorted, system font first.
    public static func availableFamilies() -> [String] {
        let families = NSFontManager.shared.availableFontFamilies.sorted()
        return [FontSettings.systemFamilyLabel] + families
    }
}
