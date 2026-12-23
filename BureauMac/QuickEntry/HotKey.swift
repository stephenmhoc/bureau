import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A system-wide shortcut, registered with `RegisterEventHotKey` so it works without Accessibility permission.
final class HotKey {
    struct Combo: Codable, Equatable {
        var keyCode: UInt32
        /// Carbon modifier flags (`controlKey`, `optionKey`, `cmdKey`, `shiftKey`).
        var modifiers: UInt32

        /// ⌃⌥Space. Things uses ⌃Space; that clashes with input-source switching on many Macs.
        static let quickEntry = Combo(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey))
        /// ⌃⌥⇧Space, for Quick Entry with Autofill. Things uses ⌃⌥Space, which is Bureau's plain Quick Entry.
        static let autofill = Combo(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey | shiftKey))
        static let autofillAlternative = Combo(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey | cmdKey))
        /// ⌃⌥N, for Quick Note. Apple's own, 🌐Q, can't be registered.
        static let quickNote = Combo(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(controlKey | optionKey))
        static let quickNoteAlternative = Combo(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(controlKey | optionKey | shiftKey))

        /// Suggestions, best first.
        static let autofills = [autofill, autofillAlternative, Combo(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey))]
        static let quickNotes = [quickNote, quickNoteAlternative, Combo(keyCode: UInt32(kVK_ANSI_N), modifiers: UInt32(controlKey | optionKey | shiftKey | cmdKey))]

        init(keyCode: UInt32, modifiers: UInt32) {
            self.keyCode = keyCode
            self.modifiers = modifiers
        }

        init?(event: NSEvent) {
            var m: UInt32 = 0
            let f = event.modifierFlags
            if f.contains(.control) { m |= UInt32(controlKey) }
            if f.contains(.option) { m |= UInt32(optionKey) }
            if f.contains(.command) { m |= UInt32(cmdKey) }
            if f.contains(.shift) { m |= UInt32(shiftKey) }
            // A global shortcut needs a modifier other than Shift, or it would swallow typing everywhere.
            guard m & ~UInt32(shiftKey) != 0 else { return nil }
            self.init(keyCode: UInt32(event.keyCode), modifiers: m)
        }

        /// The same shortcut for a menu item. Nil for a key menus have no character for.
        var menuShortcut: KeyboardShortcut? {
            var m: SwiftUI.EventModifiers = []
            if modifiers & UInt32(controlKey) != 0 { m.insert(.control) }
            if modifiers & UInt32(optionKey) != 0 { m.insert(.option) }
            if modifiers & UInt32(shiftKey) != 0 { m.insert(.shift) }
            if modifiers & UInt32(cmdKey) != 0 { m.insert(.command) }
            switch Int(keyCode) {
            case kVK_Space: return KeyboardShortcut(.space, modifiers: m)
            case kVK_Return: return KeyboardShortcut(.return, modifiers: m)
            case kVK_Tab: return KeyboardShortcut(.tab, modifiers: m)
            default:
                let name = Self.keyName(keyCode).lowercased()
                guard Self.specialKeys[Int(keyCode)] == nil, name.count == 1, let c = name.first, name != "?" else { return nil }
                return KeyboardShortcut(KeyEquivalent(c), modifiers: m)
            }
        }

        var display: String {
            var s = ""
            if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
            if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
            if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
            if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
            return s + Self.keyName(keyCode)
        }

        /// Keys whose character isn't one to show.
        private static let specialKeys: [Int: String] = [
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
            kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_ANSI_KeypadEnter: "⌤",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
            kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
            kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
        ]

        static func keyName(_ code: UInt32) -> String {
            switch Int(code) {
            case kVK_Space: return "Space"
            case kVK_Return: return "↩"
            case kVK_Tab: return "⇥"
            default:
                if let name = specialKeys[Int(code)] { return name }
                // An input method for Chinese or Japanese may have no layout of its own.
                let sources = [TISCopyCurrentKeyboardLayoutInputSource(), TISCopyCurrentASCIICapableKeyboardLayoutInputSource()]
                    .compactMap { $0?.takeRetainedValue() }
                // The layout's data is only there while its source is.
                defer { withExtendedLifetime(sources) {} }
                guard let data = sources.lazy.compactMap({ TISGetInputSourceProperty($0, kTISPropertyUnicodeKeyLayoutData) }).first else { return "?" }
                let layout = unsafeBitCast(data, to: CFData.self)
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var length = 0
                let status = CFDataGetBytePtr(layout).withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { ptr in
                    UCKeyTranslate(ptr, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                   OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
                }
                return status == noErr ? String(utf16CodeUnits: chars, count: length).uppercased() : "?"
            }
        }
    }

    // Only touched on the main thread, and in deinit once nothing else can.
    nonisolated(unsafe) private var ref: EventHotKeyRef?
    nonisolated(unsafe) private var handler: EventHandlerRef?
    private let action: @MainActor () -> Void
    private static var nextID: UInt32 = 1
    private let id: UInt32

    init(_ combo: Combo, action: @escaping @MainActor () -> Void) {
        self.action = action
        id = Self.nextID
        Self.nextID += 1
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let me = Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue()
            guard hk.id == me.id else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { me.action() }
            return noErr
        }, 1, &spec, me, &handler)
        RegisterEventHotKey(combo.keyCode, combo.modifiers, EventHotKeyID(signature: OSType(0x4255_5245), id: id),  // 'BURE'
                            GetApplicationEventTarget(), 0, &ref)
    }

    /// False when another app already holds this shortcut.
    var isRegistered: Bool { ref != nil }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}
