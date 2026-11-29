import Foundation
import Testing
@testable import PiDeskCore

@Suite("settings store")
struct SettingsStoreTests {
    private func makeDefaults() -> UserDefaults {
        let suite = "pidesk.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test("defaults round-trip through the store")
    func roundTrip() {
        let defaults = makeDefaults()
        let store = SettingsStore(defaults: defaults)
        #expect(store.load() == AppPreferences.default)

        var prefs = AppPreferences.default
        prefs.piPathOverride = "/opt/homebrew/bin/pi"
        prefs.appearance = .dark
        prefs.terminalHeight = 300
        store.save(prefs)

        let loaded = SettingsStore(defaults: defaults).load()
        #expect(loaded.piPathOverride == "/opt/homebrew/bin/pi")
        #expect(loaded.appearance == .dark)
        #expect(loaded.terminalHeight == 300)
    }

    @Test("blank override clears the stored path")
    func clearsBlankOverride() {
        let defaults = makeDefaults()
        let store = SettingsStore(defaults: defaults)
        var prefs = AppPreferences.default
        prefs.piPathOverride = "/usr/local/bin/pi"
        store.save(prefs)

        prefs.piPathOverride = "   "
        store.save(prefs)
        #expect(store.load().piPathOverride == nil)
    }
}

@Suite("version compare")
struct VersionCompareTests {
    @Test("numeric ordering")
    func numeric() {
        #expect(VersionCompare.isNewer("1.8.0", than: "1.7.0"))
        #expect(VersionCompare.isNewer("1.7.1", than: "1.7.0"))
        #expect(VersionCompare.isNewer("2.0", than: "1.99.99"))
        #expect(!VersionCompare.isNewer("1.7.0", than: "1.7.0"))
        #expect(!VersionCompare.isNewer("1.6.9", than: "1.7.0"))
    }

    @Test("prefixes and suffixes are tolerated")
    func prefixes() {
        #expect(VersionCompare.isNewer("v1.8.0", than: "1.7.0"))
        #expect(VersionCompare.isNewer("1.8.0-beta.2", than: "1.7.0"))
        #expect(VersionCompare.components("1.2.3") == [1, 2, 3])
        #expect(VersionCompare.components("nonsense") == nil)
    }
}

@Suite("update checker")
struct UpdateCheckerTests {
    @Test("payload parsing")
    func parsesPayload() {
        #expect(UpdateChecker.parseLatestPiVersion(#"{"version":"1.8.0"}"#) == "1.8.0")
        #expect(UpdateChecker.parseLatestPiVersion(#"{"version":"  1.8.0 "}"#) == "1.8.0")
        #expect(UpdateChecker.parseLatestPiVersion(#"{"version":""}"#) == nil)
        #expect(UpdateChecker.parseLatestPiVersion("not json") == nil)
    }

    @Test("update availability compares current and latest")
    func availability() {
        #expect(PiUpdateInfo(currentVersion: "1.7.0", latestVersion: "1.8.0").updateAvailable)
        #expect(!PiUpdateInfo(currentVersion: "1.8.0", latestVersion: "1.8.0").updateAvailable)
        #expect(!PiUpdateInfo(currentVersion: "1.8.0", latestVersion: nil).updateAvailable)
        #expect(!PiUpdateInfo(currentVersion: nil, latestVersion: "1.8.0").updateAvailable)
    }

    @Test("installed version is read from --version output")
    func installedVersion() async {
        let script = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fake-pi-version-\(UUID().uuidString).sh")
        try? "#!/bin/sh\necho '1.7.0'\n".write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }

        let version = await UpdateChecker.installedPiVersion(executable: script)
        #expect(version == "1.7.0")
    }
}

@Suite("shell runner")
struct ShellRunnerTests {
    @Test("captures stdout and status")
    func capturesOutput() async {
        let result = await ShellRunner.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo hello; echo oops >&2; exit 3"])
        #expect(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "hello")
        #expect(result.stderr.contains("oops"))
        #expect(result.status == 3)
        #expect(!result.succeeded)
    }

    @Test("times out long commands")
    func timesOut() async {
        let result = await ShellRunner.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "sleep 5"], timeout: 0.3)
        #expect(result.timedOut)
        #expect(!result.succeeded)
    }

    @Test("runs in the requested directory")
    func workingDirectory() async {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        let result = await ShellRunner.run(URL(fileURLWithPath: "/bin/pwd"), currentDirectory: dir)
        #expect(result.stdout.contains(dir.lastPathComponent))
    }
}
