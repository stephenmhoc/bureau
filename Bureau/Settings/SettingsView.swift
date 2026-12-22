import BureauKit
import SwiftUI

/// Settings, from the Lists screen.
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {}
                .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// The first screen, until this device is connected to a server.
struct WelcomeView: View {
    var body: some View {
        ContentUnavailableView("Welcome to Bureau", systemImage: "star", description: Text("Connect to your server to begin."))
    }
}
