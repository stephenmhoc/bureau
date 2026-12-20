import BureauCore
import BureauEngine
import BureauKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Sync", systemImage: "arrow.triangle.2.circlepath") { SyncSettings() }
        }
        .scenePadding()
        .frame(width: 520)
    }
}

private struct GeneralSettings: View {
    @Environment(QuickEntryController.self) private var quickEntry
    @Environment(AppModel.self) private var model
    @State private var combo: HotKey.Combo = .quickEntry

    var body: some View {
        Form {
            LabeledContent("Quick Entry") {
                VStack(alignment: .trailing, spacing: 4) {
                    ShortcutRecorder(combo: $combo, defaultCombo: .quickEntry)
                    if !quickEntry.isRegistered {
                        Text("Another app is using this shortcut.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            Text("Opens a small window over any app to add a to-do. Type a date, #list, @tag or !deadline right in the title.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if model.reminders.permission == .denied {
                Section {
                    LabeledContent {
                        Button("Open Notification Settings…", action: model.reminders.openNotificationSettings)
                    } label: {
                        Text("Reminders")
                        Text("Notifications are turned off for Bureau, so reminders won't appear.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task { await model.reminders.readPermission() }
        .onAppear { combo = quickEntry.combo }
        .onChange(of: combo) { _, new in quickEntry.combo = new }
    }
}

private struct SyncSettings: View {
    @Environment(AppModel.self) private var model
    @State private var link = ""
    @State private var error: String?
    @State private var confirmDisconnect = false

    var body: some View {
        Form {
            if let c = model.connection {
                Section {
                    LabeledContent("Server", value: c.serverURL.host() ?? c.serverURL.absoluteString)
                    LabeledContent("This Mac", value: c.deviceName)
                    LabeledContent("Status") { SyncStatusLabel(status: model.syncStatus) }
                    if model.syncStatus.unconfirmed > 0 {
                        LabeledContent("Waiting to send", value: "\(model.syncStatus.unconfirmed) changes")
                    }
                } footer: {
                    Text("Every request is sealed to this server's key before it leaves the Mac, so the network in between sees only ciphertext.")
                }
                if model.syncStatus.rejectedCount > 0 {
                    RejectedChangesSection()
                }
                Section {
                    HStack {
                        Button("Sync Now", action: model.syncNow)
                        if model.syncStatus.phase == .unauthorized || model.syncStatus.phase == .updateRequired {
                            Button("Try Again", action: model.restartSync)
                        }
                        Spacer()
                        Button("Disconnect…", role: .destructive) { confirmDisconnect = true }
                    }
                }
            } else {
                Section {
                    TextField("Setup link", text: $link, prompt: Text("bureau://connect?…"), axis: .vertical)
                        .lineLimit(2...4)
                        .font(.body.monospaced())
                    HStack {
                        if let error { Text(error).foregroundStyle(.red).font(.callout) }
                        Spacer()
                        Button("Connect", action: connect)
                            .keyboardShortcut(.defaultAction)
                            .disabled(link.isEmpty)
                    }
                } header: {
                    Text("Connect to your Bureau server")
                } footer: {
                    Text("On the server's machine, run scripts/deploy.sh new-token <name-for-this-mac>, which copies a bureau:// setup link to the clipboard, and paste it here. The link holds this Mac's token: it's kept in the Keychain and nowhere else.")
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Disconnect this Mac from the server?", isPresented: $confirmDisconnect) {
            Button("Disconnect and Erase This Mac's Copy", role: .destructive) { model.disconnect(eraseLocalData: true) }
            Button("Disconnect, Keep the Copy") { model.disconnect(eraseLocalData: false) }
        } message: {
            if model.syncStatus.unconfirmed > 0 {
                Text("\(model.syncStatus.unconfirmed) changes haven't reached the server yet. Erasing loses them.")
            } else {
                Text("Everything is on the server. You can connect again with a new setup link.")
            }
        }
    }

    private func connect() {
        do {
            try model.connect(setupLink: link)
            link = ""
            error = nil
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "That isn't a valid setup link."
        }
    }
}

/// Changes the server refused: what each was and why, with a way to send it again where that could work, and to
/// dismiss it once seen.
private struct RejectedChangesSection: View {
    @Environment(AppModel.self) private var model
    @State private var changes: [RejectedChange] = []
    @State private var retryError: String?

    var body: some View {
        Section {
            ForEach(changes) { change in
                LabeledContent {
                    HStack {
                        if change.canRetry {
                            Button("Try Again") { retry(change) }
                        }
                        Button("Dismiss") { model.dismissRejected([change.id]) }
                    }
                    .controlSize(.small)
                } label: {
                    Text(Self.title(change))
                    Text(change.reason + " " + change.made.formatted(.relative(presentation: .named)))
                }
            }
            if let retryError {
                Text(retryError).foregroundStyle(.red).font(.callout)
            }
        } header: {
            HStack {
                Text("Refused by the server")
                Spacer()
                if changes.count > 1 {
                    Button("Dismiss All") { model.dismissRejected(changes.map(\.id)) }
                        .controlSize(.small)
                }
            }
        } footer: {
            Text("These changes made on this Mac didn't reach the server, so they're not on your other devices.")
        }
        .onAppear(perform: reload)
        .onChange(of: model.syncStatus.rejectedCount) { reload() }
    }

    private func reload() { changes = model.rejectedChanges() }

    private func retry(_ change: RejectedChange) {
        Task {
            do {
                try await model.retryRejected(change.id)
                retryError = nil
            } catch {
                retryError = "This change can't be sent again."
            }
            reload()
        }
    }

    private static func title(_ change: RejectedChange) -> String {
        let thing = switch change.record.type {
        case .todo: "to-do"
        case .note: "note"
        case .project: "project"
        case .area: "area"
        case .heading: "heading"
        case .attachment: "attachment"
        case .link: "link"
        case .agent: "agent"
        case .device: "device"
        case .session: "session"
        case .settings: "settings"
        }
        let aThing = ("aeiou".contains(thing.first!) ? "an " : "a ") + thing
        return switch change.kind {
        case .create: "New \(thing)"
        case .set: "Change to \(aThing)"
        case .delete: "Deleting \(aThing)"
        case .restore: "Restoring \(aThing)"
        case .purge: "Deleting \(aThing) for good"
        case .noteEdit: "Edit to a note"
        case .review: "Review of a note's changes"
        case .undoSession: "Undo"
        }
    }
}

/// One line of sync status, for Settings and the sidebar's footer.
struct SyncStatusLabel: View {
    let status: SyncStatus

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Label {
                Text(text(now: context.date))
            } icon: {
                Circle().fill(color).frame(width: 7, height: 7)
            }
        }
    }

    private var color: Color {
        switch status.phase {
        case .idle: status.lastSynced == nil ? .secondary : .green
        case .syncing: .blue
        case .offline: .orange
        case .unauthorized, .updateRequired: .red
        }
    }

    private func text(now: Date) -> String {
        switch status.phase {
        case .syncing: return "Syncing…"
        case .offline: return status.unconfirmed > 0 ? "Offline, \(status.unconfirmed) changes waiting" : "Offline"
        case .unauthorized: return "The server no longer accepts this Mac"
        case .updateRequired: return "Update Bureau to keep syncing"
        case .idle:
            guard let last = status.lastSynced else { return "Not synced yet" }
            if now.timeIntervalSince(last) < 60 { return "Synced just now" }
            return "Synced " + last.formatted(.relative(presentation: .named))
        }
    }
}
