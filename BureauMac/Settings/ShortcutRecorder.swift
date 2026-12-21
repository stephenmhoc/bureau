import AppKit
import SwiftUI

/// Click, then press the new shortcut. Esc cancels; Delete resets to the default.
struct ShortcutRecorder: View {
    @Binding var combo: HotKey.Combo
    let defaultCombo: HotKey.Combo
    var recordingChanged: (Bool) -> Void = { _ in }
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            Text(recording ? "Type shortcut…" : combo.display)
                .monospacedDigit()
                .frame(minWidth: 110)
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        recordingChanged(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch Int(event.keyCode) {
            case 53: stop()                                           // Esc
            case 51, 117: combo = defaultCombo; stop()                // Delete
            default:
                if let c = HotKey.Combo(event: event) { combo = c; stop() } else { NSSound.beep() }
            }
            return nil
        }
    }

    private func stop() {
        guard recording else { return }
        recording = false
        recordingChanged(false)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
