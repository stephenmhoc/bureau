import AppKit
import SwiftUI

/// Click, then press the new shortcut. Esc cancels; Delete resets to the default.
struct ShortcutRecorder: View {
    @Binding var combo: HotKey.Combo
    let defaultCombo: HotKey.Combo
    @Binding var recording: Bool
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording.toggle()
        } label: {
            Text(recording ? "Type shortcut…" : combo.display)
                .monospacedDigit()
                .frame(minWidth: 110)
        }
        .onChange(of: recording) { _, on in on ? listen() : stopListening() }
        .onDisappear {
            stopListening()
            recording = false
        }
    }

    private func listen() {
        stopListening()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch Int(event.keyCode) {
            case 53: recording = false                                // Esc
            case 51, 117: combo = defaultCombo; recording = false     // Delete
            default:
                if let c = HotKey.Combo(event: event) { combo = c; recording = false } else { NSSound.beep() }
            }
            return nil
        }
    }

    private func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
