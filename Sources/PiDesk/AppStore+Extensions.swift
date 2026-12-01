import Foundation
import SwiftUI
import PiDeskCore

@MainActor
extension AppStore {
    /// `setWidget` is fire-and-forget: same key replaces, no lines removes.
    func applyWidget(_ widget: ExtensionWidget) {
        guard !widget.lines.isEmpty else {
            widgets.removeAll { $0.key == widget.key }
            return
        }
        let capped = widget.capped(to: Self.widgetLineLimit)
        if let index = widgets.firstIndex(where: { $0.key == widget.key }) {
            widgets[index] = capped
        } else {
            widgets.append(capped)
        }
    }

    func answerExtensionDialog(value: String?, confirmed: Bool?) {
        guard let dialog = extensionDialog, let controller else { return }
        controller.respond(to: dialog.id, value: value, confirmed: confirmed)
        extensionDialog = nil
        extensionDialogDraft = ""
    }

    func preview(_ path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        previewFile = FilePreview.load(path: expanded)
    }

    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        status = text.count > 60 ? "Copied" : "Copied: \(text)"
    }
}
