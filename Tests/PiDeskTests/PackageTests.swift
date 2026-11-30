import Foundation
import Testing
@testable import PiDeskCore

@Suite("packages")
struct PackageTests {
    @Test("settings entries may be strings or {source, skills}")
    func parsesSettingsEntries() {
        let packages = PackageCatalog.parse([
            "npm:pi-notify",
            ["source": "npm:pi-subagents", "skills": ["review", "plan"]],
            ["skills": []],
            "",
        ])
        #expect(packages.map(\.source) == ["npm:pi-notify", "npm:pi-subagents"])
        #expect(packages.last?.skills == ["review", "plan"])
        #expect(packages.first?.kind == .npm)
    }

    @Test("duplicates are dropped")
    func deduplicates() {
        let packages = PackageCatalog.parse(["npm:a", "npm:a", ["source": "npm:a"]])
        #expect(packages.count == 1)
    }

    @Test("sources are classified")
    func classifiesSources() {
        #expect(PiPackage.classify("npm:pi-web-access") == .npm)
        #expect(PiPackage.classify("git:github.com/dct74/pi-imessage-patched") == .git)
        #expect(PiPackage.classify("extensions/pi-open-tui-local") == .local)
        #expect(PiPackage.classify("../../.funes/agents/pi") == .local)
        #expect(PiPackage.classify("/abs/path") == .local)
        #expect(PiPackage.classify("weird") == .unknown)
    }

    @Test("display names strip the scheme and keep the last path component")
    func displayNames() {
        #expect(PiPackage(source: "npm:@user/pkg").displayName == "@user/pkg")
        #expect(PiPackage(source: "git:github.com/u/r").displayName == "github.com/u/r")
        #expect(PiPackage(source: "extensions/my-ext").displayName == "my-ext")
    }

    @Test("pi list output is parsed, including the filtered marker")
    func parsesListOutput() {
        let output = """
        User packages:
          npm:pi-subagents (filtered)
            /Users/apple/.pi/agent/npm/node_modules/pi-subagents
          extensions/pi-open-tui-local
            /Users/apple/.pi/agent/extensions/pi-open-tui-local
          ../../.funes/agents/pi
            /Users/apple/.funes/agents/pi
        """
        let packages = PackageCatalog.parseListOutput(output)
        #expect(packages.map(\.source) == ["npm:pi-subagents", "extensions/pi-open-tui-local", "../../.funes/agents/pi"])
    }

    @Test("missing or broken settings files yield no packages")
    func toleratesMissingSettings() {
        #expect(PackageCatalog.load(settingsURL: URL(fileURLWithPath: "/definitely/missing.json")).isEmpty)

        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pidesk-settings-\(UUID().uuidString).json")
        try? "{\"packages\": [\"npm:x\"]}".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(PackageCatalog.load(settingsURL: url).map(\.source) == ["npm:x"])
    }
}
