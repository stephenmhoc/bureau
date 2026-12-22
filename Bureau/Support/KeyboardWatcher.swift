import GameController
import Observation

/// Whether a hardware keyboard is attached, for showing shortcuts only to someone who can press them.
@MainActor
@Observable
final class KeyboardWatcher {
    private(set) var isConnected = GCKeyboard.coalesced != nil
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    init() {
        for name in [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect] {
            tasks.append(Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: name).map({ _ in () }) {
                    self?.isConnected = GCKeyboard.coalesced != nil
                }
            })
        }
    }

    isolated deinit { tasks.forEach { $0.cancel() } }
}
