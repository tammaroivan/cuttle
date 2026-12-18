import AppKit
import Carbon.HIToolbox

/// Posts synthetic keystrokes tagged so Cuttle's own event tap lets them through.
enum Keystrokes {
    /// "PMASK": set on every event Cuttle posts, so the tap ignores it.
    static let marker: Int64 = 0x504D_4153_4B

    /// Posts ⌘+key. The key code is looked up for the current layout, so ⌘Z is ⌘Z on AZERTY too.
    static func command(_ character: Character, fallbackKeyCode: CGKeyCode) {
        let code = keyCode(for: character) ?? fallbackKeyCode
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
            e.flags = .maskCommand
            e.setIntegerValueField(.eventSourceUserData, value: marker)
            e.post(tap: .cghidEventTap)
        }
    }

    /// Re-posts a captured key-down (and a matching key-up), optionally with different modifier flags.
    static func repost(_ down: CGEvent, flags: CGEventFlags? = nil) {
        if let flags { down.flags = flags }
        down.setIntegerValueField(.eventSourceUserData, value: marker)
        down.post(tap: .cghidEventTap)
        if let up = down.copy() {
            up.type = .keyUp
            up.post(tap: .cghidEventTap)
        }
    }

    /// Key codes per keyboard layout and character.
    private static var cache: [String: CGKeyCode] = [:]

    /// The key that types `character` on the current layout. Nil (so the caller uses the QWERTY code)
    /// on "… – QWERTY ⌘" layouts, where shortcuts follow QWERTY positions.
    private static func keyCode(for character: Character) -> CGKeyCode? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        func property(_ key: CFString) -> UnsafeMutableRawPointer? { TISGetInputSourceProperty(source, key) }
        let name = property(kTISPropertyLocalizedName).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? ""
        if name.hasSuffix("⌘") { return nil }
        let id = property(kTISPropertyInputSourceID).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? name
        let cacheKey = id + "|" + String(character)
        if let c = cache[cacheKey] { return c }
        guard let ptr = property(kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        let target = String(character).lowercased()
        return data.withUnsafeBytes { raw -> CGKeyCode? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in 0..<128 {
                var deadKeys: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, 4, &length, &chars)
                if status == noErr, length > 0, String(utf16CodeUnits: chars, count: length).lowercased() == target {
                    cache[cacheKey] = CGKeyCode(code)
                    return CGKeyCode(code)
                }
            }
            return nil
        }
    }
}
