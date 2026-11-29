import AppKit
import SwiftUI
import PiDeskCore

// The Command Line Tools toolchain ships no SwiftUIMacros plugin, so `@State` is
// unavailable here. Expansion state lives in AppStore instead of per-view state.

// MARK: - Markdown + code

struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(MarkdownSplitter.split(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case let .prose(content):
                    Text(Self.attributed(content))
                        .textSelection(.enabled)
                        .font(.system(size: 12.5))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case let .code(language, code):
                    CodeBlockView(language: language, code: code)
                }
            }
        }
    }

    static func attributed(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }
}

struct CodeBlockView: View {
    let language: String?
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(language?.uppercased() ?? "CODE")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                }
                .buttonStyle(.plain)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)

            Divider()

            ScrollView(.horizontal, showsIndicators: false) {
                Text(Self.highlighted(code, language: language))
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    static func highlighted(_ code: String, language: String?) -> AttributedString {
        let text = code as NSString
        var result = AttributedString()
        var cursor = 0

        for span in CodeHighlighter.spans(in: code, language: language).sorted(by: { $0.range.location < $1.range.location }) {
            let start = max(cursor, min(span.range.location, text.length))
            let end = min(start + span.range.length, text.length)
            guard end >= start else { continue }
            if start > cursor {
                result += AttributedString(text.substring(with: NSRange(location: cursor, length: start - cursor)))
            }
            var piece = AttributedString(text.substring(with: NSRange(location: start, length: end - start)))
            piece.foregroundColor = color(for: span.kind)
            result += piece
            cursor = end
        }

        if cursor < text.length {
            result += AttributedString(text.substring(from: cursor))
        }
        return result
    }

    static func color(for kind: HighlightKind) -> Color {
        switch kind {
        case .keyword: return Color(red: 0.79, green: 0.42, blue: 0.83)
        case .string: return Color(red: 0.34, green: 0.65, blue: 0.38)
        case .comment: return Color(nsColor: .tertiaryLabelColor)
        case .number: return Color(red: 0.85, green: 0.55, blue: 0.25)
        }
    }
}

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
                        .font(.system(size: 8, weight: .semibold))
                    Text("Thinking")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                Text(text)
                    .font(.system(size: 11.5))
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
                        .font(.system(size: 8, weight: .semibold))
                    Text(workflow.summary)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                    if workflow.isError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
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
                MarkdownText(text: workflow.finalText)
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
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 3)
                    Text(call.name)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    Text(call.argumentPreview)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if call.isError {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.orange)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    if let path = previewPath {
                        Button {
                            onPreview(path)
                        } label: {
                            Label("Preview \((path as NSString).lastPathComponent)", systemImage: "doc.text.magnifyingglass")
                                .font(.system(size: 10.5))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    }
                    CodeBlockView(language: nil, code: call.arguments)
                    if let result = call.result, !result.isEmpty {
                        CodeBlockView(language: nil, code: result)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 8)
            }
        }
    }
}
