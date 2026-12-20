import AppKit
import Carbon.HIToolbox
import CuttleCore

private func cuttleTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    // The tap's run loop source is on the main run loop.
    return MainActor.assumeIsolated {
        Unmanaged<PasteInterceptor>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
    }
}

/// Global ⌘V interceptor.
///
/// Flow: swallow ⌘V → decide if the frontmost app/tab is a target → swap the clipboard
/// for a masked copy → re-post ⌘V (tagged so we let it through) → restore the original clipboard.
/// ⌥⌘V in a target pastes the clipboard as-is, once; ⌥⌘M adds the selection to Always mask
/// (each if enabled in settings).
@MainActor
final class PasteInterceptor {
    static let shared = PasteInterceptor()

    private enum Mode { case mask, raw }

    private var tap: CFMachPort?
    private var busy = false
    private var swallowKeyUpFor: Int64?

    /// What the last masked paste did, so the toast's Undo can swap it for the original.
    private struct LastPaste {
        let original: String
        let pid: pid_t
        let vEvent: CGEvent
    }
    private var lastPaste: LastPaste?

    /// Forgets the last paste's original text (when Cuttle forgets its values).
    func forgetLastPaste() { lastPaste = nil }

    private var runLoopSource: CFRunLoopSource?
    private static let keyEvents: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)

    var isRunning: Bool { tap != nil }

    /// Returns false until Accessibility permission is granted.
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        // The tap lives on the main run loop, so the callback runs on the main thread.
        guard let tap = Self.makeTap(callback: cuttleTapCallback, owner: self) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        runLoopSource = source
        return true
    }

    func stop() {
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        runLoopSource = nil
    }

    /// False once Accessibility access is gone. `probe` also creates (and drops) a test tap, which
    /// fails straight away after a revoke even while AXIsProcessTrusted() still says yes.
    func isHealthy(probe: Bool) -> Bool {
        guard let tap, CFMachPortIsValid(tap), AXIsProcessTrusted() else { return false }
        if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
        guard probe else { return true }
        guard let test = Self.makeTap(callback: { _, _, event, _ in Unmanaged.passUnretained(event) }, owner: nil) else { return false }
        CFMachPortInvalidate(test)
        return true
    }

    private static func makeTap(callback: CGEventTapCallBack, owner: PasteInterceptor?) -> CFMachPort? {
        CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                          eventsOfInterest: keyEvents, callback: callback,
                          userInfo: owner.map { Unmanaged.passUnretained($0).toOpaque() })
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        // Our own re-posted events.
        if event.getIntegerValueField(.eventSourceUserData) == Keystrokes.marker { return pass }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyUp {
            if let k = swallowKeyUpFor, k == keyCode { swallowKeyUpFor = nil; return nil }
            return pass
        }

        // Cheapest checks first: this runs for every key-down in every app.
        let flags = event.flags
        let settings = AppSettings.shared
        guard type == .keyDown, flags.contains(.maskCommand), !flags.contains(.maskControl),
              !settings.isPaused else { return pass }
        // ⌥⌘M only where pastes are masked; elsewhere it keeps its usual meaning (Minimise All, say).
        if flags.contains(.maskAlternate), !flags.contains(.maskShift), settings.alwaysMaskShortcut, isM(event),
           let (_, bundleID) = MaskingContext.frontmostCandidate(),
           FrontmostTracker.shared.place?.bundleID == bundleID, FrontmostTracker.shared.protection().masks {
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                DispatchQueue.main.async { AlwaysMaskSelection.run() }
            }
            swallowKeyUpFor = keyCode
            return nil
        }
        guard isV(event) else { return pass }
        let mode: Mode = flags.contains(.maskAlternate) && settings.rawPasteShortcut ? .raw : .mask

        // Everything outside a possible target: untouched, zero latency.
        guard let (app, bundleID) = MaskingContext.frontmostCandidate() else { return pass }

        // Never let an unmasked paste slip through via key repeat or a double-tap mid-flight.
        if busy || event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return nil }
        guard let copy = event.copy() else { return pass }

        busy = true
        swallowKeyUpFor = keyCode
        let appName = app.localizedName ?? bundleID
        let pid = app.processIdentifier
        DispatchQueue.main.async {
            self.process(copy, mode: mode, bundleID: bundleID, appName: appName, pid: pid)
        }
        return nil
    }

    /// True for the key that pastes. Decided by what the shortcut types *with* ⌘ held, which follows
    /// layouts like "Dvorak – QWERTY ⌘" and non-Latin layouts. With ⌥ also held that's "√" or "◊",
    /// so fall back to the key without modifiers, then to the QWERTY key code.
    private func isV(_ e: CGEvent) -> Bool {
        let event = NSEvent(cgEvent: e)
        if let typed = event?.characters?.lowercased(), !typed.isEmpty, typed != "√", typed != "◊" {
            return typed == "v"
        }
        if let bare = event?.charactersIgnoringModifiers?.lowercased(), !bare.isEmpty {
            return bare == "v"
        }
        return e.getIntegerValueField(.keyboardEventKeycode) == kVK_ANSI_V
    }

    /// ⌥⌘M: same idea as `isV`, but ⌥ always changes what's typed ("µ"), so go by the bare key.
    private func isM(_ e: CGEvent) -> Bool {
        if let bare = NSEvent(cgEvent: e)?.charactersIgnoringModifiers?.lowercased(), !bare.isEmpty, bare != "µ" {
            return bare == "m"
        }
        return e.getIntegerValueField(.keyboardEventKeycode) == kVK_ANSI_M
    }

    private func process(_ original: CGEvent, mode: Mode, bundleID: String, appName: String, pid: pid_t) {
        MaskingContext.evaluate(bundleID: bundleID, appName: appName) { context in
            self.paste(original, mode: mode, context: context, pid: pid)
            self.busy = false
        }
    }

    private func paste(_ original: CGEvent, mode: Mode, context: MaskingContext.Result, pid: pid_t) {
        if mode == .raw {
            // In a target, ⌥⌘V becomes a plain, unmasked ⌘V. Elsewhere it keeps its usual meaning.
            if context.active {
                ClipboardWatcher.shared.restoreNow()   // a masked swap may still be on the clipboard
                var plain = original.flags
                plain.remove(.maskAlternate)
                Keystrokes.repost(original, flags: plain)
            } else {
                Keystrokes.repost(original)
            }
            return
        }

        guard context.active, let text = ClipboardWatcher.shared.userText else {
            Keystrokes.repost(original)
            return
        }
        let result = AppModel.shared.masker.mask(text)
        guard !result.matches.isEmpty else {
            Keystrokes.repost(original)
            return
        }

        // Long enough for a busy app (still rendering the last big paste) to read the masked copy.
        ClipboardWatcher.shared.swapIn(result.text, restoreAfter: AppSettings.shared.restoreClipboard ? 1.0 : nil)
        lastPaste = LastPaste(original: text, pid: pid, vEvent: original.copy() ?? original)
        Keystrokes.repost(original)
        Banner.shared.showMasked(result.items, in: context.location)
        AppModel.shared.didUseVault()
    }

    /// Replaces the last masked paste with the original text: ⌘Z in the target app, then a raw ⌘V.
    /// False if the app pasted into isn't in front any more.
    @discardableResult
    func undoLastPaste() -> Bool {
        guard let last = lastPaste else { return false }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == last.pid else { return false }
        lastPaste = nil
        // The original stays on the clipboard for the ⌘V below, then the user's clipboard comes back.
        ClipboardWatcher.shared.swapIn(last.original, restoreAfter: 0.72)
        Keystrokes.command("z", fallbackKeyCode: CGKeyCode(kVK_ANSI_Z))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            Keystrokes.repost(last.vEvent.copy() ?? last.vEvent, flags: .maskCommand)
        }
        return true
    }
}

/// Decides whether the frontmost app or browser tab is one where Cuttle masks and unmasks.
@MainActor
enum MaskingContext {
    /// The frontmost app, if it isn't Cuttle and could be a target.
    static func frontmostCandidate() -> (app: NSRunningApplication, bundleID: String)? {
        guard let app = NSWorkspace.shared.frontmostApplication, let bundleID = app.bundleIdentifier,
              bundleID != Bundle.main.bundleIdentifier, mightApply(bundleID: bundleID) else { return nil }
        return (app, bundleID)
    }

    /// Cheap check (no AppleScript): could this app be a target at all? Browsers count only once added
    /// in Settings; ones that can't report their tab (Firefox…) are added as apps.
    static func mightApply(bundleID: String) -> Bool {
        let settings = AppSettings.shared
        return settings.targetApps.contains(bundleID)
            || (settings.targetBrowsers.contains(bundleID) && !settings.urlPatterns.isEmpty)
    }

    typealias Result = (active: Bool, location: String)

    /// Full check, answered on the main thread. For browsers this reads the tab URL in the background.
    static func evaluate(bundleID: String, appName: String, completion: @escaping (Result) -> Void) {
        let settings = AppSettings.shared
        if settings.targetApps.contains(bundleID) { return completion((true, appName)) }
        guard mightApply(bundleID: bundleID) else { return completion((false, appName)) }
        ContextDetector.currentURL(bundleID: bundleID) { url in
            if let url {
                completion((settings.matchesURL(url), URL(string: url)?.host ?? appName))
            } else {
                completion((settings.maskWhenURLUnknown, appName))   // fail closed by default
            }
        }
    }
}
