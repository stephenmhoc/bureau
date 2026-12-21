import SwiftUI

/// Settings › General: the shortcuts for Quick Entry and for Quick Entry with Autofill.
struct QuickEntryShortcutRows: View {
    @Environment(QuickEntryController.self) private var quickEntry
    @State private var combo: HotKey.Combo = .quickEntry
    @State private var autofillCombo: HotKey.Combo = .autofill
    @State private var autofillEnabled = false
    @State private var clash: Clash?

    private enum Clash { case quickEntry, autofill }

    var body: some View {
        LabeledContent("Shortcut for Quick Entry:") {
            VStack(alignment: .trailing, spacing: 4) {
                ShortcutRecorder(combo: Binding { combo } set: { new in
                    clash = quickEntry.setCombo(new) ? nil : .quickEntry
                    reload()
                }, defaultCombo: .quickEntry, recordingChanged: recording)
                if clash == .quickEntry {
                    problem("Quick Entry with Autofill has that shortcut.")
                } else if !quickEntry.isRegistered {
                    problem("Another app is using this shortcut.")
                }
            }
        }
        .onAppear(perform: reload)
        LabeledContent {
            VStack(alignment: .trailing, spacing: 4) {
                ShortcutRecorder(combo: Binding { autofillCombo } set: { new in
                    clash = quickEntry.setAutofillCombo(new) ? nil : .autofill
                    reload()
                }, defaultCombo: quickEntry.shortcuts.defaultAutofill, recordingChanged: recording)
                    .disabled(!autofillEnabled)
                if clash == .autofill {
                    problem("Quick Entry has that shortcut.")
                } else if autofillEnabled, !quickEntry.isAutofillRegistered {
                    problem("Another app is using this shortcut.")
                }
            }
        } label: {
            Toggle("Enable shortcut for Quick Entry with Autofill", isOn: Binding { autofillEnabled } set: { new in
                quickEntry.setAutofillEnabled(new)
                reload()
            })
            .toggleStyle(.checkbox)
            Text("Fills in the web page, email or file in front. macOS asks before Bureau can read from each app.")
        }
    }

    private func problem(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.red)
    }

    /// The current shortcuts would otherwise open Quick Entry instead of being recorded.
    private func recording(_ on: Bool) {
        if on { clash = nil }
        quickEntry.shortcutsPaused = on
    }

    private func reload() {
        combo = quickEntry.shortcuts.quickEntry
        autofillCombo = quickEntry.shortcuts.autofill
        autofillEnabled = quickEntry.shortcuts.autofillEnabled
    }
}
