import Foundation
import SwiftUI
import PiDeskCore

@MainActor
extension AppStore {
    func refreshPackages() {
        packages = PackageCatalog.load(settingsURL: PackageCatalog.settingsURL())
    }

    func installPackage() {
        let source = packageSourceInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return }
        packageSourceInput = ""
        runPackageCommand(["install", source], label: "Install \(source)")
    }

    func removePackage(_ package: PiPackage) {
        runPackageCommand(["remove", package.source], label: "Remove \(package.source)")
    }

    func updatePackages() {
        runPackageCommand(["update"], label: "Update all packages")
    }

    /// Runs `pi install|remove|update` and folds stdout/stderr into the panel log.
    func runPackageCommand(_ arguments: [String], label: String) {
        guard !packageBusy, let binary = locatePi() else {
            if locatePi() == nil { packageLog.append("pi binary not found") }
            return
        }
        packageBusy = true
        appendPackageLog("$ pi \(arguments.joined(separator: " "))")
        Task {
            let result = await ShellRunner.run(
                binary.url,
                arguments: arguments,
                currentDirectory: URL(fileURLWithPath: NSHomeDirectory()),
                environment: packageCommandEnvironment(binary: binary),
                timeout: 180
            )
            let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !stdout.isEmpty { appendPackageLog(stdout) }
            if !stderr.isEmpty { appendPackageLog(stderr) }
            appendPackageLog(result.timedOut ? "timed out" : "\(label): exit \(result.status)")
            packageBusy = false
            refreshPackages()
        }
    }

    /// pi spawns node for its own package operations; keep the child PATH intact.
    func packageCommandEnvironment(binary: PiBinary) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = PiDiscovery.childPath(prepending: [binary.url.deletingLastPathComponent().path])
        return env
    }

    func clearPackageLog() {
        packageLog.removeAll()
    }

    func appendPackageLog(_ line: String) {
        packageLog.append(line)
        if packageLog.count > 400 {
            packageLog.removeFirst(packageLog.count - 400)
        }
    }
}
