import Foundation
import Testing
@testable import PiDeskCore

@Suite("font settings")
struct FontSettingsTests {
    private func makeDefaults() -> UserDefaults {
        let suite = "pidesk.fonts.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test("scale follows the size relative to the default")
    func scale() {
        var fonts = FontSettings.default
        #expect(fonts.uiScale == 1)
        #expect(fonts.chatScale == 1)

        fonts.uiSize = 15
        fonts.chatSize = 18.75
        #expect(abs(fonts.uiScale - 1.2) < 0.001)
        #expect(abs(fonts.chatScale - 1.5) < 0.001)

        // Guard against silly values.
        fonts.uiSize = 1
        #expect(fonts.uiScale >= 0.6)
    }

    @Test("settings round-trip through the store")
    func roundTrip() {
        let defaults = makeDefaults()
        let store = SettingsStore(defaults: defaults)
        #expect(store.load().fonts == FontSettings.default)

        var prefs = AppPreferences.default
        prefs.fonts = FontSettings(uiFamily: "Menlo", uiSize: 14, chatFamily: "Georgia", chatSize: 16)
        store.save(prefs)

        let loaded = SettingsStore(defaults: defaults).load()
        #expect(loaded.fonts.uiFamily == "Menlo")
        #expect(loaded.fonts.uiSize == 14)
        #expect(loaded.fonts.chatFamily == "Georgia")
        #expect(loaded.fonts.chatSize == 16)
    }

    @Test("the system family label clears the stored family")
    func systemFamilyClearsStoredValue() {
        let defaults = makeDefaults()
        let store = SettingsStore(defaults: defaults)
        var prefs = AppPreferences.default
        prefs.fonts = FontSettings(uiFamily: "Menlo", uiSize: 13, chatFamily: "Georgia", chatSize: 14)
        store.save(prefs)

        prefs.fonts.uiFamily = FontSettings.systemFamilyLabel
        prefs.fonts.chatFamily = nil
        store.save(prefs)

        let loaded = store.load().fonts
        #expect(loaded.uiFamily == nil)
        #expect(loaded.chatFamily == nil)
        #expect(loaded.uiSize == 13)
    }
}

@Suite("window layout persistence")
struct SidebarWidthTests {
    private func makeDefaults() -> UserDefaults {
        let suite = "pidesk.layout.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test("sidebar width round-trips and is clamped to the allowed range")
    func widthRoundTrip() {
        let defaults = makeDefaults()
        let store = SettingsStore(defaults: defaults)
        #expect(store.load().sidebarWidth == AppPreferences.defaultSidebarWidth)

        var prefs = AppPreferences.default
        prefs.sidebarWidth = 460
        store.save(prefs)
        #expect(SettingsStore(defaults: defaults).load().sidebarWidth == 460)

        // Out-of-range values are clamped at construction time.
        let tooWide = AppPreferences(piPathOverride: nil, appearance: .system, terminalHeight: 220, sidebarWidth: 5000)
        #expect(tooWide.sidebarWidth == AppPreferences.sidebarWidthRange.upperBound)
        let tooNarrow = AppPreferences(piPathOverride: nil, appearance: .system, terminalHeight: 220, sidebarWidth: 10)
        #expect(tooNarrow.sidebarWidth == AppPreferences.sidebarWidthRange.lowerBound)
    }
}
