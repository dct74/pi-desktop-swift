import AppKit
import SwiftUI
import PiDeskCore

struct TerminalLine: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let isError: Bool
}

/// Line-based command dock (same model as the Tauri build's terminal panel: each
/// line runs through the user's shell and the output is captured).
struct TerminalDock: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Label("Terminal", systemImage: "terminal")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(store.terminalDirectory.path)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                if store.terminalRunning {
                    ProgressView().controlSize(.small)
                }
                Button("Clear") { store.clearTerminal() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                Button {
                    store.showTerminal = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close terminal")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(store.terminalLines) { line in
                        Text(line.text)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(line.isError ? Color.red : Color.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(10)
            }

            Divider()

            HStack(spacing: 6) {
                Text("$")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                TextField("command", text: $store.terminalCommand)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, design: .monospaced))
                    .onSubmit { store.runTerminalCommand() }
                Button("Run") { store.runTerminalCommand() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .disabled(store.terminalRunning || store.terminalCommand.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

struct SettingsSheet: View {
    @ObservedObject var store: AppStore
    @Binding var isPresented: Bool
    @StateObject private var draft = SettingsDraft()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Settings").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Done") {
                    store.savePreferences(draft.preferences)
                    isPresented = false
                }
            }
            .padding(12)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    section("pi CLI") {
                        HStack(spacing: 6) {
                            TextField("/path/to/pi (empty = auto detect)", text: $draft.piPathOverrideText)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                            Button("Browse…") { draft.browseForPi() }
                        }
                        Text("Resolved: \(store.piBinaryPath.isEmpty ? "not found" : store.piBinaryPath)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    section("Appearance") {
                        Picker("", selection: $draft.appearance) {
                            Text("System").tag(AppPreferences.Appearance.system)
                            Text("Light").tag(AppPreferences.Appearance.light)
                            Text("Dark").tag(AppPreferences.Appearance.dark)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        HStack {
                            Text("Terminal height")
                            Slider(value: $draft.terminalHeight, in: 120...420, step: 20)
                            Text("\(Int(draft.terminalHeight)) px")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .font(.system(size: 11.5))
                    }

                    section("Updates") {
                        HStack(spacing: 10) {
                            Text("Pi Desk \(UpdateChecker.appVersion)")
                            Button(store.checkingUpdates ? "Checking…" : "Check pi version") {
                                store.checkPiUpdates()
                            }
                            .disabled(store.checkingUpdates)
                        }
                        .font(.system(size: 11.5))
                        Text("Notifications: \(NotificationPresenter.shared.statusDescription) — Pi Desk shows an in-app banner when the system refuses (unsigned builds cannot post alerts).")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let info = store.updateInfo {
                            Text("pi: \(info.currentVersion ?? "unknown") · latest: \(info.latestVersion ?? "unknown")")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                            if info.updateAvailable, let latest = info.latestVersion {
                                Text("Update available: npm install -g @earendil-works/pi-coding-agent@latest (\(latest))")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.orange)
                                    .textSelection(.enabled)
                            }
                        }
                    }

                    section("About") {
                        Text("Pi Desk is a SwiftUI front-end for the pi coding agent. Sessions, extensions and credentials live in ~/.pi/agent and are shared with the CLI.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
            }
        }
        .frame(width: 560, height: 520)
        .onAppear { draft.reset(from: store.preferences) }
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }
}

final class SettingsDraft: ObservableObject {
    @Published var piPathOverrideText = ""
    @Published var appearance: AppPreferences.Appearance = .system
    @Published var terminalHeight: Double = 220

    var preferences: AppPreferences {
        AppPreferences(
            piPathOverride: piPathOverrideText.trimmingCharacters(in: .whitespaces).isEmpty ? nil : piPathOverrideText,
            appearance: appearance,
            terminalHeight: terminalHeight
        )
    }

    func reset(from prefs: AppPreferences) {
        piPathOverrideText = prefs.piPathOverride ?? ""
        appearance = prefs.appearance
        terminalHeight = prefs.terminalHeight
    }

    func browseForPi() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            piPathOverrideText = url.path
        }
    }
}
