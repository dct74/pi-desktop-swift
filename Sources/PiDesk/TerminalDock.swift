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
                    .font(AppFont.ui(10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(store.terminalDirectory.path)
                    .font(AppFont.mono(10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                if store.terminalRunning {
                    ProgressView().controlSize(.small)
                }
                Button("Clear") { store.clearTerminal() }
                    .buttonStyle(.plain)
                    .font(AppFont.ui(10.5))
                    .tip("Clear terminal output")
                Button {
                    store.showTerminal = false
                } label: {
                    Image(systemName: "xmark")
                        .font(AppFont.ui(9, weight: .semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close terminal")
                .tip("Close terminal")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(store.terminalLines) { line in
                        Text(line.text)
                            .font(AppFont.mono(11))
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
                    .font(AppFont.mono(11))
                    .foregroundStyle(.secondary)
                TextField("command", text: $store.terminalCommand)
                    .textFieldStyle(.plain)
                    .font(AppFont.mono(11.5))
                    .onSubmit { store.runTerminalCommand() }
                Button("Run") { store.runTerminalCommand() }
                    .buttonStyle(.plain)
                    .font(AppFont.ui(10.5))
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
                Text("Settings").font(AppFont.ui(13, weight: .semibold))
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
                                .font(AppFont.mono(11.5))
                            Button("Browse…") { draft.browseForPi() }
                        }
                        Text("Resolved: \(store.piBinaryPath.isEmpty ? "not found" : store.piBinaryPath)")
                            .font(AppFont.mono(10.5))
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
                                .font(AppFont.mono(10.5))
                                .foregroundStyle(.secondary)
                        }
                        .font(AppFont.ui(11.5))
                    }

                    section("Interface font") {
                        fontRow(
                            family: $draft.uiFamily,
                            size: $draft.uiSize,
                            range: 9...20,
                            sample: "Sidebar · buttons · status"
                        )
                    }

                    section("Conversation font") {
                        fontRow(
                            family: $draft.chatFamily,
                            size: $draft.chatSize,
                            range: 9...22,
                            sample: "Assistant reply, code and tool output"
                        )
                    }

                    section("Updates") {
                        HStack(spacing: 10) {
                            Text("Pi Desk \(UpdateChecker.appVersion)")
                            Button(store.checkingUpdates ? "Checking…" : "Check pi version") {
                                store.checkPiUpdates()
                            }
                            .disabled(store.checkingUpdates)
                        }
                        .font(AppFont.ui(11.5))
                        if let info = store.updateInfo {
                            Text("pi: \(info.currentVersion ?? "unknown") · latest: \(info.latestVersion ?? "unknown")")
                                .font(AppFont.mono(11))
                                .foregroundStyle(.secondary)
                            if info.updateAvailable, let latest = info.latestVersion {
                                Text("Update available: npm install -g @earendil-works/pi-coding-agent@latest (\(latest))")
                                    .font(AppFont.ui(10.5))
                                    .foregroundStyle(.orange)
                                    .textSelection(.enabled)
                            }
                        }
                    }

                    section("About") {
                        Text("Pi Desk is a SwiftUI front-end for the pi coding agent. Sessions, extensions and credentials live in ~/.pi/agent and are shared with the CLI.")
                            .font(AppFont.ui(11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
            }
        }
        .frame(width: 560, height: 520)
        .onAppear {
            draft.reset(from: store.preferences)
            store.loadFontFamiliesIfNeeded()
        }
        // Fonts apply live so the sliders show their effect immediately.
        .onChange(of: draft.fonts) { _, fonts in
            var next = store.preferences
            next.fonts = fonts
            store.savePreferences(next)
        }
    }

    private func fontRow(
        family: Binding<String>,
        size: Binding<Double>,
        range: ClosedRange<Double>,
        sample: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker("", selection: family) {
                    Text("System").tag(FontSettings.systemFamilyLabel)
                    ForEach(store.availableFontFamilies.filter { $0 != FontSettings.systemFamilyLabel }, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 220)

                Slider(value: size, in: range, step: 0.5)
                Text(String(format: "%.1f pt", size.wrappedValue))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)
            }
            Text(sample)
                .font(previewFont(family: family.wrappedValue, size: size.wrappedValue))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func previewFont(family: String, size: Double) -> Font {
        family == FontSettings.systemFamilyLabel
            ? .system(size: size)
            : .custom(family, size: size)
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(AppFont.ui(9.5, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }
}

final class SettingsDraft: ObservableObject {
    @Published var piPathOverrideText = ""
    @Published var appearance: AppPreferences.Appearance = .system
    @Published var terminalHeight: Double = 220
    @Published var uiFamily: String = FontSettings.systemFamilyLabel
    @Published var uiSize: Double = FontSettings.default.uiSize
    @Published var chatFamily: String = FontSettings.systemFamilyLabel
    @Published var chatSize: Double = FontSettings.default.chatSize
    @Published var sidebarWidth: Double = AppPreferences.defaultSidebarWidth

    var fonts: FontSettings {
        FontSettings(
            uiFamily: uiFamily == FontSettings.systemFamilyLabel ? nil : uiFamily,
            uiSize: uiSize,
            chatFamily: chatFamily == FontSettings.systemFamilyLabel ? nil : chatFamily,
            chatSize: chatSize
        )
    }

    var preferences: AppPreferences {
        AppPreferences(
            piPathOverride: piPathOverrideText.trimmingCharacters(in: .whitespaces).isEmpty ? nil : piPathOverrideText,
            appearance: appearance,
            terminalHeight: terminalHeight,
            fonts: fonts,
            // Carried through untouched: the sheet does not edit the layout, and
            // rebuilding it with the initialiser default would reset the column width
            // every time Settings is opened and closed.
            sidebarWidth: sidebarWidth
        )
    }

    func reset(from prefs: AppPreferences) {
        piPathOverrideText = prefs.piPathOverride ?? ""
        appearance = prefs.appearance
        terminalHeight = prefs.terminalHeight
        uiFamily = prefs.fonts.uiFamily ?? FontSettings.systemFamilyLabel
        uiSize = prefs.fonts.uiSize
        chatFamily = prefs.fonts.chatFamily ?? FontSettings.systemFamilyLabel
        chatSize = prefs.fonts.chatSize
        sidebarWidth = prefs.sidebarWidth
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
