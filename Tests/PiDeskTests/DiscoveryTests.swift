import Foundation
import Testing
@testable import PiDeskCore

@Suite("pi discovery")
struct DiscoveryTests {
    @Test("env override wins over PATH")
    func envOverrideWins() throws {
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let binary = tempDir.appendingPathComponent("pi")
        try "#!/bin/sh\nexit 0\n".write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let located = PiDiscovery.locate(env: ["PI_DESKTOP_PI_PATH": binary.path, "PATH": ""])
        #expect(located?.url.lastPathComponent == "pi")
        #expect(located?.source == "env:PI_DESKTOP_PI_PATH")
    }

    @Test("search directories are deduplicated and include common prefixes")
    func searchDirectoriesDeduplicate() {
        let directories = PiDiscovery.searchDirectories(env: ["PATH": "/a/bin:/a/bin:/b/bin", "HOME": "/home/u"])
        #expect(Array(directories.prefix(2)) == ["/a/bin", "/b/bin"])
        #expect(directories.contains("/opt/homebrew/bin"))
        #expect(directories.contains("/home/u/.npm-global/bin"))
    }

    @Test("a missing override is ignored")
    func missingOverrideIsIgnored() {
        let located = PiDiscovery.locate(
            env: ["PI_DESKTOP_PI_PATH": "/definitely/not/here", "PATH": ""],
            includeFallbackDirectories: false
        )
        #expect(located == nil)
    }
}

@Suite("child process PATH")
struct ChildPathTests {
    @Test("node-capable prefixes are always included")
    func includesNodePrefixes() {
        let path = PiDiscovery.childPath(prepending: ["/opt/homebrew/bin"])
        let parts = path.split(separator: ":").map(String.init)
        #expect(parts.first == "/opt/homebrew/bin")
        #expect(parts.contains("/usr/local/bin"))
        #expect(parts.contains("\(NSHomeDirectory())/.npm-global/bin"))
        #expect(Set(parts).count == parts.count, "PATH must not contain duplicates")
    }

    @Test("the shim is kept for execution, the symlink target only for display")
    func keepsShim() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("cli.js")
        try "#!/usr/bin/env node\n".write(to: target, atomically: true, encoding: .utf8)
        let shim = dir.appendingPathComponent("pi")
        try FileManager.default.createSymbolicLink(at: shim, withDestinationURL: target)
        defer { try? FileManager.default.removeItem(at: dir) }

        let located = PiDiscovery.locate(env: ["PATH": dir.path, "HOME": NSHomeDirectory()])
        #expect(located?.url.lastPathComponent == "pi")
        #expect(located?.isNodeScript == true)
    }
}
