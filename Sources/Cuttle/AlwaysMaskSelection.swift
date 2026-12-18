import AppKit
import Carbon.HIToolbox

/// ⌥⌘M: adds the selected text in the frontmost app to Always mask, for values detection missed.
@MainActor
enum AlwaysMaskSelection {
    /// Longer than this is almost certainly a stray selection, not a name or an ID.
    private static let maxLength = 120

    static func run() {
        if let text = accessibilitySelection() {
            add(text)
            return
        }
        // Some apps (many web views) don't expose the selection; copy it instead, then put the clipboard back.
        let pb = NSPasteboard.general
        let before = PasteboardSnapshot(pb)
        let count = pb.changeCount
        Keystrokes.command("c", fallbackKeyCode: CGKeyCode(kVK_ANSI_C))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            let copied = pb.changeCount != count ? pb.string(forType: .string) : nil
            if pb.changeCount != count { ClipboardWatcher.shared.write(before) }
            add(copied)
        }
    }

    private static func add(_ raw: String?) {
        let text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return Banner.shared.showMessage("Select the text to mask first", symbol: "text.cursor", duration: 2.5)
        }
        guard text.count <= maxLength, !text.contains(where: \.isNewline) else {
            return Banner.shared.showMessage("Select a single value, like a name or an ID", symbol: "exclamationmark.circle", duration: 2.5)
        }
        AppSettings.shared.addLine(text, to: \.customTermsText)
        let shown = text.count > 28 ? text.prefix(26) + "…" : Substring(text)
        Banner.shared.showMessage("Will always mask \u{201C}\(shown)\u{201D}", symbol: "plus", duration: 2.5)
    }

    /// The focused element's selected text, read through Accessibility.
    private static func accessibilitySelection() -> String? {
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &value) == .success,
              let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
