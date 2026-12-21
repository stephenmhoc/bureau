import Foundation

/// The two global shortcuts, kept in preferences. They can never be the same.
struct QuickEntryShortcuts {
    var defaults: UserDefaults = .standard

    static let quickEntryKey = "quickEntryShortcut"
    static let autofillKey = "quickEntryAutofillShortcut"
    static let autofillEnabledKey = "quickEntryAutofillEnabled"

    var quickEntry: HotKey.Combo { read(Self.quickEntryKey) ?? .quickEntry }

    var autofill: HotKey.Combo { read(Self.autofillKey) ?? defaultAutofill }

    /// ⌃⌥⇧Space, or ⌃⌥⌘Space for someone who already gave Quick Entry that one.
    var defaultAutofill: HotKey.Combo { quickEntry == .autofill ? .autofillAlternative : .autofill }

    /// Off until turned on: it needs macOS's permission to read from other apps.
    var autofillEnabled: Bool {
        get { defaults.bool(forKey: Self.autofillEnabledKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.autofillEnabledKey) }
    }

    /// False, changing nothing, when Quick Entry with Autofill has it: a mere suggestion, not turned on, gives way.
    func setQuickEntry(_ combo: HotKey.Combo) -> Bool {
        let taken = autofillEnabled || defaults.data(forKey: Self.autofillKey) != nil
        guard !taken || combo != autofill else { return false }
        write(combo, Self.quickEntryKey)
        return true
    }

    /// False, changing nothing, when Quick Entry has it.
    func setAutofill(_ combo: HotKey.Combo) -> Bool {
        guard combo != quickEntry else { return false }
        write(combo, Self.autofillKey)
        return true
    }

    private func read(_ key: String) -> HotKey.Combo? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(HotKey.Combo.self, from: $0) }
    }

    private func write(_ combo: HotKey.Combo, _ key: String) {
        defaults.set(try? JSONEncoder().encode(combo), forKey: key)
    }
}
