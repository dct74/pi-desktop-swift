import AppKit
import SwiftUI

/// A SwiftPM executable has no storyboard, so the app is assembled by hand:
/// either run the headless self test or start a regular NSApplication with a
/// SwiftUI window inside it.
enum AppMode {
    case ui
    case selfTest(sendPrompt: Bool)
}

let arguments = CommandLine.arguments
let mode: AppMode = arguments.contains("--selftest")
    ? .selfTest(sendPrompt: arguments.contains("--selftest-send"))
    : .ui

switch mode {
case let .selfTest(sendPrompt):
    SelfTest.run(sendPrompt: sendPrompt)
case .ui:
    // The app must start on the main actor; top-level code is not isolated.
    MainActor.assumeIsolated {
        PiDeskMain.run()
    }
}
