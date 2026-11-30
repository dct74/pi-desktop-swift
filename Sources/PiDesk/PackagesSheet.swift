import AppKit
import SwiftUI
import PiDeskCore

/// List / install / remove pi packages, the panel the Tauri shell had.
struct PackagesSheet: View {
    @ObservedObject var store: AppStore
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            installRow
            Divider()
            packageList
            Divider()
            logView
        }
        .frame(width: 720, height: 620)
        .onAppear { store.refreshPackages() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("Packages").font(AppFont.ui(13, weight: .semibold))
            Text("\(store.packages.count) installed")
                .font(AppFont.ui(10.5))
                .foregroundStyle(.secondary)
            if store.packageBusy {
                ProgressView().controlSize(.small)
            }
            Spacer()
            Button("Update all") { store.updatePackages() }
                .disabled(store.packageBusy || store.packages.isEmpty)
            Button("Reload") { store.refreshPackages() }
                .disabled(store.packageBusy)
            Button("Done") { isPresented = false }
        }
        .padding(12)
    }

    private var installRow: some View {
        HStack(spacing: 8) {
            TextField("npm:pkg, git:github.com/user/repo, or a local path", text: $store.packageSourceInput)
                .textFieldStyle(.roundedBorder)
                .font(AppFont.terminalMono(11.5))
                .onSubmit { store.installPackage() }
            Button("Install") { store.installPackage() }
                .buttonStyle(.borderedProminent)
                .disabled(store.packageBusy || store.packageSourceInput.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var packageList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if store.packages.isEmpty {
                    Text("No packages in settings.json")
                        .font(AppFont.ui(11.5))
                        .foregroundStyle(.secondary)
                        .padding(16)
                }
                ForEach(store.packages) { package in
                    PackageRow(store: store, package: package)
                    Divider()
                }
            }
        }
        .frame(height: 300)
    }

    private var logView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Output").font(AppFont.ui(9.5, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if !store.packageLog.isEmpty {
                    Button("Clear") { store.clearPackageLog() }
                        .buttonStyle(.plain)
                        .font(AppFont.ui(9.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)

            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(store.packageLog.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(AppFont.terminalMono(10.5))
                            .foregroundStyle(line.hasPrefix("$ ") ? Color.secondary : Color.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(10)
            }
        }
    }
}

private struct PackageRow: View {
    @ObservedObject var store: AppStore
    let package: PiPackage

    var body: some View {
        HStack(spacing: 10) {
            Text(package.kind.label)
                .font(AppFont.ui(9, weight: .semibold))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text(package.displayName)
                    .font(AppFont.ui(12, weight: .medium))
                    .lineLimit(1)
                Text(package.source)
                    .font(AppFont.terminalMono(10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if !package.skills.isEmpty {
                Text("\(package.skills.count) skills")
                    .font(AppFont.ui(9.5))
                    .foregroundStyle(.secondary)
            }

            Button("Remove") { store.removePackage(package) }
                .buttonStyle(.plain)
                .font(AppFont.ui(10.5))
                .foregroundStyle(.red)
                .disabled(store.packageBusy)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}
