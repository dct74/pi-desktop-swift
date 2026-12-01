import AppKit
import SwiftUI
import PiDeskCore

// The Command Line Tools toolchain ships no SwiftUIMacros plugin, so `@State` is
// unavailable here. Expansion state lives in AppStore instead of per-view state.

// MARK: - Thinking

struct ThinkingView: View {
    let text: String
    let isExpanded: Bool
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 4) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(AppFont.chat(8, weight: .semibold))
                    Text("Thinking")
                        .font(AppFont.chat(10.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Text(text)
                    .font(AppFont.chat(11.5))
                    .lineSpacing(AppFont.chatLineSpacing(11.5))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 10)
            }
        }
    }
}

// MARK: - Workflow card

struct WorkflowCard: View {
    let workflow: ToolWorkflow
    let store: AppStore
    let isExpanded: Bool
    let expandedCallIds: Set<String>
    let onToggle: () -> Void
    let onToggleCall: (String) -> Void
    let onPreview: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(AppFont.chat(8, weight: .semibold))
                    Text(workflow.summary)
                        .font(AppFont.mono(11, weight: .medium))
                    if workflow.isError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(AppFont.chat(9))
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)

            if isExpanded {
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(workflow.calls) { call in
                        ToolCallRow(
                            call: call,
                            isExpanded: expandedCallIds.contains(call.id),
                            store: store,
                            onToggle: { onToggleCall(call.id) },
                            onPreview: onPreview
                        )
                        if call.id != workflow.calls.last?.id {
                            Divider().padding(.leading, 22)
                        }
                    }
                }
            }

            if !workflow.finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if isExpanded { Divider() }
                MarkdownText(text: workflow.finalText, store: store, ownerId: "wf-\(workflow.id)")
                    .padding(.horizontal, 9)
                    .padding(.top, isExpanded ? 9 : 0)
                    .padding(.bottom, isExpanded ? 9 : 6)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }
}

struct ToolCallRow: View {
    let call: ToolCallEntry
    let isExpanded: Bool
    let store: AppStore
    let onToggle: () -> Void
    let onPreview: (String) -> Void

    /// Tool arguments often carry a file path; offer a preview when they do.
    private var previewPath: String? {
        guard let data = call.arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        for key in ["path", "file_path", "filePath", "cwd"] {
            if let value = object[key] as? String, !value.isEmpty,
               FileManager.default.fileExists(atPath: (value as NSString).expandingTildeInPath) {
                return value
            }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: onToggle) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(AppFont.chat(7, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 3)
                    Text(call.name)
                        .font(AppFont.mono(10.5, weight: .medium))
                    Text(call.argumentPreview)
                        .font(AppFont.mono(10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if call.isError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(AppFont.chat(8))
                            .foregroundStyle(.orange)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .padding(.horizontal, 9)
            .padding(.vertical, 5)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    if let path = previewPath {
                        Button {
                            onPreview(path)
                        } label: {
                            Label("Preview \((path as NSString).lastPathComponent)", systemImage: "doc.text.magnifyingglass")
                                .font(AppFont.chat(10.5))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                        .pointerCursor()
                    }
                    CodeBlockView(language: nil, code: call.arguments, identifier: "args-\(call.id)", store: store)
                    if let result = call.result, !result.isEmpty {
                        CodeBlockView(language: nil, code: result, identifier: "out-\(call.id)", store: store)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 8)
            }
        }
    }
}
