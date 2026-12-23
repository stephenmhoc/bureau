import Foundation

/// The global shortcuts, kept in preferences. No two can be the same.
struct QuickEntryShortcuts {
    enum Kind: CaseIterable {
        case quickEntry, autofill, quickNote

        var title: String {
            switch self {
            case .quickEntry: "Quick Entry"
            case .autofill: "Quick Entry with Autofill"
            case .quickNote: "Quick Note"
            }
        }

        fileprivate var key: String {
            switch self {
            case .quickEntry: QuickEntryShortcuts.quickEntryKey
            case .autofill: QuickEntryShortcuts.autofillKey
            case .quickNote: QuickEntryShortcuts.quickNoteKey
            }
        }
    }

    var defaults: UserDefaults = .standard

    static let quickEntryKey = "quickEntryShortcut"
    static let autofillKey = "quickEntryAutofillShortcut"
    static let autofillEnabledKey = "quickEntryAutofillEnabled"
    static let quickNoteKey = "quickNoteShortcut"

    var quickEntry: HotKey.Combo { read(Self.quickEntryKey) ?? .quickEntry }

    var autofill: HotKey.Combo { read(Self.autofillKey) ?? defaultAutofill }

    var quickNote: HotKey.Combo { read(Self.quickNoteKey) ?? defaultQuickNote }

    /// ⌃⌥⇧Space, or ⌃⌥⌘Space for someone who already gave another that one. Two others can have two, so there's a third.
    var defaultAutofill: HotKey.Combo { first(of: HotKey.Combo.autofills, besides: Self.quickNoteKey) }

    /// ⌃⌥N, or ⌃⌥⇧N for someone who already gave another that one.
    var defaultQuickNote: HotKey.Combo { first(of: HotKey.Combo.quickNotes, besides: Self.autofillKey) }

    private func first(of combos: [HotKey.Combo], besides key: String) -> HotKey.Combo {
        let taken = [quickEntry, read(key)]
        return combos.first { !taken.contains($0) } ?? combos[0]
    }

    /// Off until turned on: it needs macOS's permission to read from other apps.
    var autofillEnabled: Bool {
        get { defaults.bool(forKey: Self.autofillEnabledKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.autofillEnabledKey) }
    }

    func combo(_ kind: Kind) -> HotKey.Combo {
        switch kind {
        case .quickEntry: quickEntry
        case .autofill: autofill
        case .quickNote: quickNote
        }
    }

    /// Which other one has it. A mere suggestion gives way, unless it's Quick Entry's own or it's turned on.
    func holder(of combo: HotKey.Combo, besides kind: Kind) -> Kind? {
        Kind.allCases.first { other in
            guard other != kind, self.combo(other) == combo else { return false }
            return switch other {
            case .quickEntry: true
            case .autofill: autofillEnabled || defaults.data(forKey: other.key) != nil
            case .quickNote: defaults.data(forKey: other.key) != nil
            }
        }
    }

    /// False, changing nothing, when another has it.
    func set(_ kind: Kind, _ combo: HotKey.Combo) -> Bool {
        guard holder(of: combo, besides: kind) == nil else { return false }
        defaults.set(try? JSONEncoder().encode(combo), forKey: kind.key)
        return true
    }

    func setQuickEntry(_ combo: HotKey.Combo) -> Bool { set(.quickEntry, combo) }
    func setAutofill(_ combo: HotKey.Combo) -> Bool { set(.autofill, combo) }

    private func read(_ key: String) -> HotKey.Combo? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(HotKey.Combo.self, from: $0) }
    }
}
