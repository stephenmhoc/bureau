import SwiftUI

/// Settings › General: the shortcuts for Quick Entry, for Quick Entry with Autofill and for Quick Note.
struct QuickEntryShortcutRows: View {
    @Environment(QuickEntryController.self) private var quickEntry
    @State private var combos: [QuickEntryShortcuts.Kind: HotKey.Combo] = [:]
    @State private var autofillEnabled = false
    /// The one that was refused, and the one that has its shortcut.
    @State private var clash: (refused: QuickEntryShortcuts.Kind, holder: QuickEntryShortcuts.Kind)?
    /// The one being recorded. Only one at a time, as each listens to every key.
    @State private var recorded: QuickEntryShortcuts.Kind?

    var body: some View {
        LabeledContent("Shortcut for Quick Entry:") { recorder(.quickEntry, defaultCombo: .quickEntry) }
            .onAppear(perform: reload)
            // The current shortcuts would otherwise open Quick Entry instead of being recorded.
            .onChange(of: recorded) { _, now in
                if now != nil { clash = nil }
                quickEntry.shortcutsPaused = now != nil
            }
            .onDisappear { quickEntry.shortcutsPaused = false }
        LabeledContent {
            recorder(.autofill, defaultCombo: quickEntry.shortcuts.defaultAutofill, isOn: autofillEnabled)
        } label: {
            Toggle("Enable shortcut for Quick Entry with Autofill", isOn: Binding { autofillEnabled } set: { new in
                if !new, recorded == .autofill { recorded = nil }
                quickEntry.setAutofillEnabled(new)
                reload()
            })
            .toggleStyle(.checkbox)
            Text("Fills in the web page, email or file in front. macOS asks before Bureau can read from each app. Bureau can’t tell Safari’s private windows apart, so it reads those too.")
        }
        LabeledContent {
            recorder(.quickNote, defaultCombo: quickEntry.shortcuts.defaultQuickNote)
        } label: {
            Text("Shortcut for Quick Note:")
            Text("Opens a small page over any app. What you write is saved as you go.")
        }
    }

    private func recorder(_ kind: QuickEntryShortcuts.Kind, defaultCombo: HotKey.Combo, isOn: Bool = true) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            ShortcutRecorder(combo: Binding { combos[kind] ?? defaultCombo } set: { new in
                clash = quickEntry.set(kind, new).map { (kind, $0) }
                reload()
            }, defaultCombo: defaultCombo, recording: Binding { recorded == kind } set: { on in
                if on { recorded = kind } else if recorded == kind { recorded = nil }
            })
            .disabled(!isOn)
            if let clash, clash.refused == kind {
                problem("\(clash.holder.title) has that shortcut.")
            } else if isOn, !quickEntry.isRegistered(kind) {
                problem("Another app is using this shortcut.")
            }
        }
    }

    private func problem(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.red)
    }

    private func reload() {
        for kind in QuickEntryShortcuts.Kind.allCases { combos[kind] = quickEntry.shortcuts.combo(kind) }
        autofillEnabled = quickEntry.shortcuts.autofillEnabled
    }
}
