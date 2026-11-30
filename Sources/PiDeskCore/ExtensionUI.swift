import Foundation

/// A dialog an extension asked pi to show. Relayed to the UI; the answer goes
/// back through `PiSessionController.respond(to:value:confirmed:)`.
public struct ExtensionDialog: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case select(options: [String])
        case confirm
        case input(placeholder: String?, prefill: String?)
        case editor(prefill: String?)
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let message: String?
    public let timeoutMs: Int?

    public init(id: String, kind: Kind, title: String, message: String?, timeoutMs: Int?) {
        self.id = id
        self.kind = kind
        self.title = title
        self.message = message
        self.timeoutMs = timeoutMs
    }
}

/// A persistent text block an extension pins above or below the composer.
public struct ExtensionWidget: Identifiable, Sendable, Equatable {
    public enum Placement: String, Sendable {
        case aboveEditor
        case belowEditor
    }

    public var id: String { key }
    public let key: String
    public let lines: [String]
    public let placement: Placement

    public init(key: String, lines: [String], placement: Placement = .aboveEditor) {
        self.key = key
        self.lines = lines
        self.placement = placement
    }

    /// Chatty extensions can emit hundreds of lines; keep a sane ceiling.
    public func capped(to limit: Int) -> ExtensionWidget {
        guard lines.count > limit else { return self }
        return ExtensionWidget(key: key, lines: Array(lines.prefix(limit)), placement: placement)
    }
}

public enum ExtensionUIParser {
    public enum Outcome: Sendable, Equatable {
        case dialog(ExtensionDialog)
        case notify(message: String, level: String)
        case status(key: String, text: String)
        case widget(ExtensionWidget)
        case title(String)
        case editorText(String)
        case unsupported(method: String)
    }

    public static func parse(_ event: JsonObject) -> (id: String, outcome: Outcome)? {
        guard let id = event["id"] as? String, let method = event["method"] as? String else { return nil }
        let title = (event["title"] as? String) ?? ""
        let message = event["message"] as? String
        let timeout = event["timeout"] as? Int

        switch method {
        case "select":
            let options = (event["options"] as? [String]) ?? []
            return (id, .dialog(ExtensionDialog(id: id, kind: .select(options: options), title: title, message: message, timeoutMs: timeout)))
        case "confirm":
            return (id, .dialog(ExtensionDialog(id: id, kind: .confirm, title: title, message: message, timeoutMs: timeout)))
        case "input":
            return (id, .dialog(ExtensionDialog(
                id: id,
                kind: .input(placeholder: event["placeholder"] as? String, prefill: event["prefill"] as? String),
                title: title,
                message: message,
                timeoutMs: timeout
            )))
        case "editor":
            return (id, .dialog(ExtensionDialog(
                id: id,
                kind: .editor(prefill: event["prefill"] as? String),
                title: title,
                message: message,
                timeoutMs: timeout
            )))
        case "notify":
            let level = (event["notifyType"] as? String) ?? "info"
            return (id, .notify(message: message ?? "", level: level))
        case "setStatus":
            let key = (event["statusKey"] as? String) ?? "status"
            let text = (event["statusText"] as? String) ?? ""
            return (id, .status(key: key, text: text))
        case "setWidget":
            let key = (event["widgetKey"] as? String) ?? "widget"
            let lines = ((event["widgetLines"] as? [Any]) ?? []).compactMap { $0 as? String }
            let placement = ExtensionWidget.Placement(
                rawValue: (event["widgetPlacement"] as? String) ?? "aboveEditor"
            ) ?? .aboveEditor
            return (id, .widget(ExtensionWidget(key: key, lines: lines, placement: placement)))
        case "setTitle":
            return (id, .title(title.isEmpty ? ((event["text"] as? String) ?? "") : title))
        case "set_editor_text", "setEditorText":
            return (id, .editorText((event["text"] as? String) ?? ""))
        default:
            return (id, .unsupported(method: method))
        }
    }
}

public enum ExtensionUIRequestDefaults {
    /// Initial text for the dialog's text field.
    public static func initialText(for dialog: ExtensionDialog) -> String {
        switch dialog.kind {
        case .input(_, let prefill):
            return prefill ?? ""
        case let .editor(prefill):
            return prefill ?? ""
        case .select, .confirm:
            return ""
        }
    }
}
