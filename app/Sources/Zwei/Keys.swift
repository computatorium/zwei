import AppKit
import Carbon.HIToolbox

enum Keys {
    static let codes: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F,
        "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
        "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R,
        "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
        "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
        "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "space": kVK_Space, "enter": kVK_Return, "tab": kVK_Tab, "escape": kVK_Escape, "delete": kVK_Delete,
        "forwarddelete": kVK_ForwardDelete, "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow,
        "right": kVK_RightArrow, "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
        "`": kVK_ANSI_Grave, "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket,
        "]": kVK_ANSI_RightBracket, "\\": kVK_ANSI_Backslash, ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote,
        ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7,
        "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]
    static let names: [Int: String] = Dictionary(codes.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })

    static let glyphs: [String: String] = [
        "cmd": "⌘", "alt": "⌥", "ctrl": "⌃", "shift": "⇧", "enter": "↩", "escape": "esc", "tab": "⇥",
        "space": "␣", "delete": "⌫", "up": "↑", "down": "↓", "left": "←", "right": "→",
    ]

    static func chord(_ e: NSEvent) -> String {
        var out = ""
        let m = e.modifierFlags
        if m.contains(.control) { out += "ctrl+" }
        if m.contains(.option) { out += "alt+" }
        if m.contains(.shift) { out += "shift+" }
        if m.contains(.command) { out += "cmd+" }
        return out + (names[Int(e.keyCode)] ?? (e.charactersIgnoringModifiers ?? "").lowercased())
    }

    static func split(_ chord: String) -> (mods: [String], key: String) {
        var parts = chord.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        if chord.hasSuffix("+") { parts = Array(parts.dropLast(2)) + ["+"] }
        guard let key = parts.last else { return ([], "") }
        return (Array(parts.dropLast()), key)
    }

    static func display(_ chord: String) -> String {
        let (mods, key) = split(chord)
        return (mods + [key]).map { glyphs[$0] ?? $0.uppercased() }.joined()
    }

    static func modifiers(_ mods: [String]) -> NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        for m in mods {
            switch m {
            case "cmd": f.insert(.command)
            case "alt": f.insert(.option)
            case "ctrl": f.insert(.control)
            case "shift": f.insert(.shift)
            default: break
            }
        }
        return f
    }

    static func equivalent(_ key: String) -> String {
        switch key {
        case "enter": return "\r"
        case "tab": return "\t"
        case "space": return " "
        case "delete": return "\u{8}"
        case "escape": return "\u{1b}"
        case "up": return String(UnicodeScalar(NSUpArrowFunctionKey)!)
        case "down": return String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case "left": return String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case "right": return String(UnicodeScalar(NSRightArrowFunctionKey)!)
        default: return key.count == 1 ? key : ""
        }
    }
}

enum Hotkeys {
    nonisolated(unsafe) static var suspended = false
    private struct Binding {
        let id: String
        let code: UInt32
        let mods: UInt32
        let ref: EventHotKeyRef
    }
    private static var refs: [UInt32: Binding] = [:]
    private static let signature = OSType(0x5A574549)
    private static var next: UInt32 = 1
    private static var installed = false

    private static func install() -> Bool {
        if installed { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hk) == noErr,
                  hk.signature == Hotkeys.signature, Hotkeys.refs[hk.id] != nil else { return OSStatus(eventNotHandledErr) }
            let token = hk.id
            if !Hotkeys.suspended {
                DispatchQueue.main.async {
                    guard let entry = Hotkeys.refs[token], !Hotkeys.suspended else { return }
                    if entry.id == "launcher" { Launcher.shared.toggle() } else { Core.call("key.fired", ["id": entry.id]) }
                }
            }
            return noErr
        }, 1, &spec, nil, nil)
        installed = status == noErr
        return installed
    }

    private static func combination(_ chord: String) -> (code: UInt32, mods: UInt32)? {
        let (mods, key) = Keys.split(chord)
        guard let code = Keys.codes[key] else { return nil }
        var carbon: UInt32 = 0
        for m in mods {
            switch m {
            case "cmd": carbon |= UInt32(cmdKey)
            case "alt": carbon |= UInt32(optionKey)
            case "ctrl": carbon |= UInt32(controlKey)
            case "shift": carbon |= UInt32(shiftKey)
            default: return nil
            }
        }
        return (UInt32(code), carbon)
    }

    static func systemUses(_ chord: String) -> Bool {
        guard let combo = combination(chord) else { return false }
        var keys: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&keys) == noErr,
              let entries = keys?.takeRetainedValue() as? [[String: NSNumber]] else { return false }
        return entries.contains {
            $0["kHISymbolicHotKeyEnabled"]?.boolValue == true &&
                $0["kHISymbolicHotKeyCode"]?.uint32Value == combo.code &&
                $0["kHISymbolicHotKeyModifiers"]?.uint32Value == combo.mods
        }
    }

    static func bind(_ id: String, _ chord: String, exclusive: Bool = false) -> Bool {
        guard install() else { return false }
        if !exclusive { unbind(id) }
        guard let combo = combination(chord) else { return false }
        if refs.values.contains(where: { $0.id == id && $0.code == combo.code && $0.mods == combo.mods }) { return true }
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: signature, id: next)
        let options = exclusive ? UInt32(kEventHotKeyExclusive) : 0
        guard RegisterEventHotKey(combo.code, combo.mods, hkID, GetApplicationEventTarget(), options, &ref) == noErr,
              let ref else { return false }
        unbind(id)
        refs[next] = Binding(id: id, code: combo.code, mods: combo.mods, ref: ref)
        next += 1
        return true
    }

    static func unbind(_ id: String) {
        for (n, entry) in refs where entry.id == id {
            UnregisterEventHotKey(entry.ref)
            refs[n] = nil
        }
    }

    static func reset() {
        for (n, entry) in refs where entry.id != "launcher" {
            UnregisterEventHotKey(entry.ref)
            refs[n] = nil
        }
    }
}
