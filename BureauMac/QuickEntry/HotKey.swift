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
                guard name.count == 1, let c = name.first, c.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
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

        static func keyName(_ code: UInt32) -> String {
            switch Int(code) {
            case kVK_Space: return "Space"
            case kVK_Return: return "↩"
            case kVK_Tab: return "⇥"
            default:
                guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
                      let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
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
