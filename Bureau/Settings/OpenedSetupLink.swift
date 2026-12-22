import BureauKit
import SwiftUI

/// A setup link opened while this device is connected. One with a new token for this same device can take the old
/// one's place, if I agree; any other needs disconnecting first.
struct OpenedSetupLink: ViewModifier {
    @Environment(AppModel.self) private var app
    @State private var error: String?

    func body(content: Content) -> some View {
        let renewal = app.renewal
        content
            .alert(renewal == nil ? "Bureau Is Already Connected" : "Use the New Setup Link?",
                   isPresented: Binding(get: { app.pendingSetupLink != nil }, set: { if !$0 { app.pendingSetupLink = nil } })) {
                if let link = renewal {
                    Button("Use New Link") {
                        do { try app.connect(setupLink: link) } catch { self.error = AppModel.describe(connecting: error) }
                    }
                    Button("Cancel", role: .cancel) {}
                }
            } message: {
                Text(renewal == nil
                    ? "The setup link you opened is for another server or device. To use it, first disconnect in Settings › Sync, keeping the copy here if changes are still waiting."
                    : "It replaces the token “\(app.connection?.deviceName ?? "")” syncs with. Your to-dos stay as they are.")
            }
            .alert("Bureau Couldn’t Use the Link", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {} message: { Text(error ?? "") }
    }
}

private extension AppModel {
    /// The opened link, when it's a new token for this device on this server.
    var renewal: String? {
        guard let text = pendingSetupLink, let now = connection, case .connection(let c) = try? SetupLink.parse(text),
              c.serverURL == now.serverURL, c.deviceName == now.deviceName else { return nil }
        return text
    }
}
