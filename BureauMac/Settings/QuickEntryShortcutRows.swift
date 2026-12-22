import SwiftUI

/// Settings › General: the shortcuts for Quick Entry and for Quick Entry with Autofill.
struct QuickEntryShortcutRows: View {
    @Environment(QuickEntryController.self) private var quickEntry
    @State private var combo: HotKey.Combo = .quickEntry
    @State private var autofillCombo: HotKey.Combo = .autofill
    @State private var autofillEnabled = false
    /// The one that was refused, having the other's shortcut.
    @State private var clash: Shortcut?
    /// The one being recorded. Only one at a time, as each listens to every key.
    @State private var recorded: Shortcut?

    private enum Shortcut { case quickEntry, autofill }

    var body: some View {
        LabeledContent("Shortcut for Quick Entry:") {
            VStack(alignment: .trailing, spacing: 4) {
                ShortcutRecorder(combo: Binding { combo } set: { new in
                    clash = quickEntry.setCombo(new) ? nil : .quickEntry
                    reload()
                }, defaultCombo: .quickEntry, recording: recording(.quickEntry))
                if clash == .quickEntry {
                    problem("Quick Entry with Autofill has that shortcut.")
                } else if !quickEntry.isRegistered {
                    problem("Another app is using this shortcut.")
                }
            }
        }
        .onAppear(perform: reload)
        // The current shortcuts would otherwise open Quick Entry instead of being recorded.
        .onChange(of: recorded) { _, now in
            if now != nil { clash = nil }
            quickEntry.shortcutsPaused = now != nil
        }
        .onDisappear { quickEntry.shortcutsPaused = false }
        LabeledContent {
            VStack(alignment: .trailing, spacing: 4) {
                ShortcutRecorder(combo: Binding { autofillCombo } set: { new in
                    clash = quickEntry.setAutofillCombo(new) ? nil : .autofill
                    reload()
                }, defaultCombo: quickEntry.shortcuts.defaultAutofill, recording: recording(.autofill))
                    .disabled(!autofillEnabled)
                if clash == .autofill {
                    problem("Quick Entry has that shortcut.")
                } else if autofillEnabled, !quickEntry.isAutofillRegistered {
                    problem("Another app is using this shortcut.")
                }
            }
        } label: {
            Toggle("Enable shortcut for Quick Entry with Autofill", isOn: Binding { autofillEnabled } set: { new in
                if !new, recorded == .autofill { recorded = nil }
                quickEntry.setAutofillEnabled(new)
                reload()
            })
            .toggleStyle(.checkbox)
            Text("Fills in the web page, email or file in front. macOS asks before Bureau can read from each app. Bureau can’t tell Safari’s private windows apart, so it reads those too.")
        }
    }

    private func problem(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.red)
    }

    private func recording(_ shortcut: Shortcut) -> Binding<Bool> {
        Binding { recorded == shortcut } set: { on in
            if on { recorded = shortcut } else if recorded == shortcut { recorded = nil }
        }
    }

    private func reload() {
        combo = quickEntry.shortcuts.quickEntry
        autofillCombo = quickEntry.shortcuts.autofill
        autofillEnabled = quickEntry.shortcuts.autofillEnabled
    }
}
