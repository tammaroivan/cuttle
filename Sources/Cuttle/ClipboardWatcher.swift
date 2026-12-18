import AppKit
import CuttleCore
import UniformTypeIdentifiers

/// Unmask on copy: when you copy text containing [NAME_1]-style tokens out of a target app
/// (the ChatGPT or Claude desktop app, or a target site in a browser), the clipboard gets the
/// real values back. No button, no extension.
///
/// macOS has no clipboard-change notification, so this polls `changeCount` (an integer read,
/// effectively free) four times a second, and only looks at the contents while tokens exist.
@MainActor
final class ClipboardWatcher {
    static let shared = ClipboardWatcher()

    private var timer: Timer?
    private var lastSeen = NSPasteboard.general.changeCount
    private var ownWrites: [Int] = []

    /// A paste swap waiting to be undone: what to put back, and the change count of our swap.
    private struct PendingRestore {
        let original: PasteboardSnapshot
        let swapCount: Int
        let work: DispatchWorkItem
    }
    private var pending: PendingRestore?

    /// The swap still on the clipboard, if any (nothing else has written since).
    private var activeSwap: PendingRestore? {
        guard let pending, NSPasteboard.general.changeCount == pending.swapCount else { return nil }
        return pending
    }

    /// The text the user actually has on the clipboard. While a paste swap is in place this is the
    /// original, not the masked copy, so a quick second ⌘V masks the real text again.
    var userText: String? {
        activeSwap?.original.string ?? NSPasteboard.general.string(forType: .string)
    }

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }   // scheduled on the main run loop
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // Cuttle's own clipboard writes are recorded so the watcher never unmasks them.

    /// Puts `text` on the clipboard. Returns its change count.
    @discardableResult
    func write(_ text: String) -> Int {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        return ownWrite([item], transient: false)
    }

    /// Puts a snapshot back. Returns its change count.
    @discardableResult
    func write(_ snapshot: PasteboardSnapshot) -> Int {
        ownWrite(snapshot.pasteboardItems, transient: false)
    }

    /// Puts `text` on the clipboard for a paste. After `restoreAfter` seconds the previous contents
    /// come back, unless something else has used the clipboard in the meantime. Both writes are
    /// marked transient, so clipboard history apps skip them: neither is something the user copied.
    ///
    /// A second swap while one is still in place (pasting twice in quick succession) keeps the first
    /// one's original and restarts the timer, so the clipboard stays masked until the app has read it.
    func swapIn(_ text: String, restoreAfter delay: TimeInterval?) {
        let previous = activeSwap?.original ?? PasteboardSnapshot(NSPasteboard.general)
        pending?.work.cancel()
        pending = nil

        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        let ours = ownWrite([item], transient: true)
        guard let delay else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.restoreNow() }
        }
        pending = PendingRestore(original: previous, swapCount: ours, work: work)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Puts the original back now if a swap is still in place (before a raw ⌥⌘V paste, say).
    func restoreNow() {
        guard let pending else { return }
        pending.work.cancel()
        self.pending = nil
        if NSPasteboard.general.changeCount == pending.swapCount {
            ownWrite(pending.original.pasteboardItems, transient: true)
        }
    }

    /// Markers from nspasteboard.org, which clipboard managers (Maccy, Raycast, Alfred…) honour.
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")

    @discardableResult
    private func ownWrite(_ items: [NSPasteboardItem], transient: Bool) -> Int {
        if let first = items.first {
            first.setString(Bundle.main.bundleIdentifier ?? "Cuttle", forType: Self.sourceType)
            if transient { first.setData(Data(), forType: Self.transientType) }
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(items)
        noteOwnWrite(pb.changeCount)
        return pb.changeCount
    }

    private func noteOwnWrite(_ changeCount: Int) {
        ownWrites.append(changeCount)
        if ownWrites.count > 16 { ownWrites.removeFirst(ownWrites.count - 16) }
        lastSeen = max(lastSeen, changeCount)
    }

    private func tick() {
        let pb = NSPasteboard.general
        let count = pb.changeCount
        guard count != lastSeen else { return }
        lastSeen = count
        guard !ownWrites.contains(count) else { return }

        let settings = AppSettings.shared
        let model = AppModel.shared
        guard settings.enabled, settings.unmaskOnCopy, model.vault.count > 0,
              let (app, bundleID) = MaskingContext.frontmostCandidate(),
              let text = pb.string(forType: .string), model.vault.containsKnownToken(text)
        else { return }
        MaskingContext.evaluate(bundleID: bundleID, appName: app.localizedName ?? bundleID) { [weak self] context in
            // The URL lookup runs in the background, so check the clipboard hasn't changed meanwhile.
            guard context.active, pb.changeCount == count else { return }
            self?.unmaskClipboard(copiedFrom: context.location)
        }
    }

    private func unmaskClipboard(copiedFrom location: String) {
        let pb = NSPasteboard.general
        let settings = AppSettings.shared
        let model = AppModel.shared
        let before = PasteboardSnapshot(pb)
        let (after, replaced) = Self.unmask(before, vault: model.vault)
        guard replaced > 0 else { return }
        let restoredCount = write(after)

        let values = plural(replaced, "value")
        model.note("Unmasked \(values) copied from \(location)")
        if settings.showToast {
            Toast.shared.show(title: "Unmasked \(values)", detail: "Copied from \(location) with real values",
                              actionTitle: "Undo", action: { [weak self] in
                guard let self, pb.changeCount == restoredCount else { return }
                write(before)
                model.note("Clipboard keeps the placeholders")
            })
        }
    }

    /// Rewrites every text flavour on the clipboard. HTML gets escaped values; RTF, which can't be
    /// edited safely as text, is dropped when it holds tokens so apps fall back to HTML or plain text.
    nonisolated static func unmask(_ snapshot: PasteboardSnapshot, vault: Vault) -> (PasteboardSnapshot, Int) {
        var total = 0
        let items = snapshot.items.map { pairs -> [(NSPasteboard.PasteboardType, Data)] in
            var plainReplaced = 0
            let out = pairs.compactMap { (type, data) -> (NSPasteboard.PasteboardType, Data)? in
                if type == .rtf || type == .rtfd || type.rawValue == UTType.flatRTFD.identifier {
                    let s = String(decoding: data, as: UTF8.self)
                    return vault.containsKnownToken(s) ? nil : (type, data)
                }
                guard let s = String(data: data, encoding: .utf8) ?? (type == .string ? String(data: data, encoding: .utf16) : nil),
                      vault.containsKnownToken(s) else { return (type, data) }
                let escape: ((String) -> String)? = type == .html ? Self.htmlEscape : nil
                let (u, n) = vault.unmask(s, escape: escape)
                if type == .string { plainReplaced = n }
                return (type, Data(u.utf8))
            }
            total += plainReplaced
            return out
        }
        return (PasteboardSnapshot(items: items), total)
    }

    nonisolated static func htmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// Full copy of every pasteboard item/type so rich text, images etc. come back intact.
struct PasteboardSnapshot {
    let items: [[(NSPasteboard.PasteboardType, Data)]]

    init(_ pb: NSPasteboard) {
        items = (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    init(items: [[(NSPasteboard.PasteboardType, Data)]]) {
        self.items = items
    }

    /// The plain text on the first item, if any.
    var string: String? {
        items.first?.first { $0.0 == .string }.flatMap { String(data: $0.1, encoding: .utf8) }
    }

    /// Fresh items to write back (an NSPasteboardItem can only be written once).
    var pasteboardItems: [NSPasteboardItem] {
        items.map { pairs in
            let item = NSPasteboardItem()
            for (type, data) in pairs { item.setData(data, forType: type) }
            return item
        }
    }
}
