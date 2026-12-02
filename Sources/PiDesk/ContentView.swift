import SwiftUI
import PiDeskCore

struct ContentView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        NavigationSplitView(columnVisibility: $store.columnVisibility) {
            SessionSidebar(store: store)
                .navigationSplitViewColumnWidth(
                    min: AppPreferences.sidebarWidthRange.lowerBound,
                    ideal: store.preferences.sidebarWidth,
                    max: AppPreferences.sidebarWidthRange.upperBound
                )
        } detail: {
            switch store.phase {
            case let .failed(message):
                FailureView(message: message, store: store)
            default:
                ChatPane(store: store)
            }
        }
        .frame(minWidth: 820, minHeight: 520)
        .preferredColorScheme(colorScheme)
        .sheet(isPresented: $store.showSettings) {
            SettingsSheet(store: store, isPresented: $store.showSettings)
        }
        .sheet(isPresented: $store.showPackages) {
            PackagesSheet(store: store, isPresented: $store.showPackages)
        }
        .sheet(isPresented: $store.showTreeSheet) {
            SessionTreeSheet(store: store, isPresented: $store.showTreeSheet)
        }
        .sheet(isPresented: $store.showForkSheet) {
            ForkSheet(store: store, isPresented: $store.showForkSheet)
        }
        .sheet(item: $store.extensionDialog) { dialog in
            ExtensionDialogSheet(store: store, dialog: dialog)
        }
        .sheet(item: $store.previewFile) { preview in
            FilePreviewSheet(preview: preview, isPresented: Binding(
                get: { store.previewFile != nil },
                set: { if !$0 { store.previewFile = nil } }
            ))
        }
        .onChange(of: store.windowTitle) { _, title in
            NSApp.windows.first?.title = title
        }
    }

    private var colorScheme: ColorScheme? {
        switch store.preferences.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

// MARK: - M3 menus

// MARK: - M5 sheets

extension ExtensionDialog.Kind {
    /// Default editor kind, used to size the dialog sheet.
    nonisolated static var editorKind: ExtensionDialog.Kind { .editor(prefill: nil) }
}

// MARK: - Attachments

/// Loads dropped file URLs from the drop providers.
enum AttachmentDropHandler {
    static func handle(_ providers: [NSItemProvider], store: AppStore) -> Bool {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()

        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                defer { group.leave() }
                guard let url else { return }
                lock.lock()
                urls.append(url)
                lock.unlock()
            }
        }

        guard providers.contains(where: { $0.canLoadObject(ofClass: URL.self) }) else { return false }

        group.notify(queue: .main) {
            let ordered = urls.sorted { $0.path < $1.path }
            MainActor.assumeIsolated {
                store.addAttachments(urls: ordered)
            }
        }
        return true
    }
}

// MARK: - Extension widgets

/// Per-widget expansion state (no @State available with the CLT toolchain).
final class WidgetExpansion: ObservableObject {
    @Published var expanded = false
}