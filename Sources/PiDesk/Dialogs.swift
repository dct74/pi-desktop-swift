import SwiftUI
import PiDeskCore

struct ExtensionDialogSheet: View {
    @ObservedObject var store: AppStore
    let dialog: ExtensionDialog

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(dialog.title.isEmpty ? "Extension" : dialog.title)
                .font(AppFont.ui(13, weight: .semibold))
            if let message = dialog.message, !message.isEmpty {
                Text(message)
                    .font(AppFont.ui(12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            switch dialog.kind {
            case let .select(options):
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(options, id: \.self) { option in
                        Button(option) {
                            store.answerExtensionDialog(value: option, confirmed: nil)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            case .confirm:
                HStack(spacing: 10) {
                    Button("Cancel") { store.answerExtensionDialog(value: nil, confirmed: false) }
                    Button("OK") { store.answerExtensionDialog(value: nil, confirmed: true) }
                        .buttonStyle(.borderedProminent)
                }
            case let .input(placeholder, _):
                TextField(placeholder ?? "", text: $store.extensionDialogDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { store.answerExtensionDialog(value: store.extensionDialogDraft, confirmed: nil) }
                dialogActions(value: store.extensionDialogDraft)
            case .editor:
                TextEditor(text: $store.extensionDialogDraft)
                    .font(AppFont.mono(11.5))
                    .frame(minHeight: 180)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12)))
                dialogActions(value: store.extensionDialogDraft)
            }

            if let timeout = dialog.timeoutMs, timeout > 0 {
                Text("auto-cancels in \(timeout / 1000)s")
                    .font(AppFont.ui(10))
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(width: 460, height: dialog.kind == .editorKind ? 420 : nil)
    }

    private func dialogActions(value: String) -> some View {
        HStack(spacing: 10) {
            Button("Cancel") { store.answerExtensionDialog(value: nil, confirmed: nil) }
            Button("Submit") { store.answerExtensionDialog(value: value, confirmed: nil) }
                .buttonStyle(.borderedProminent)
        }
    }
}

struct FilePreviewSheet: View {
    let preview: FilePreview
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(preview.path)
                    .font(AppFont.mono(11))
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                Button("Done") { isPresented = false }
            }
            .padding(12)
            Divider()
            if let error = preview.error {
                Text(error)
                    .foregroundStyle(.secondary)
                    .padding(16)
            } else if preview.isBinary {
                Text("Binary file — no preview.")
                    .foregroundStyle(.secondary)
                    .padding(16)
            } else {
                ScrollView([.vertical, .horizontal]) {
                    Text(preview.text)
                        .font(AppFont.mono(11))
                        .textSelection(.enabled)
                        .padding(12)
                }
                if preview.truncated {
                    Divider()
                    Text("Truncated at \(FilePreview.byteLimit / 1024) KB")
                        .font(AppFont.ui(10))
                        .foregroundStyle(.secondary)
                        .padding(8)
                }
            }
        }
        .frame(width: 780, height: 560)
    }
}
