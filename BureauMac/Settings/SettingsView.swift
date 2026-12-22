import BureauCore
import BureauEngine
import BureauKit
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Sync", systemImage: "arrow.triangle.2.circlepath") { SyncSettings() }
            Tab("Devices", systemImage: "laptopcomputer.and.iphone") { DevicesSettings() }
        }
        .scenePadding()
        .frame(width: 520)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(GeneralPreferences.logModeKey) private var logMode: ListSession.LogMode = .immediately
    @AppStorage(GeneralPreferences.badgeKey) private var badge: BadgeCount = .today
    @AppStorage(GeneralPreferences.appearanceKey) private var appearance: AppAppearance = .automatic
    @AppStorage(GeneralPreferences.groupTodayKey) private var groupToday = false
    @AppStorage(GeneralPreferences.quickEntryDestinationKey) private var destination: QuickEntryDestination = .inbox

    var body: some View {
        Form {
            Section {
                Picker("Move completed items to Logbook:", selection: $logMode) {
                    ForEach(ListSession.LogMode.allCases, id: \.self) { Text($0.title) }
                }
                Picker("Badge count:", selection: $badge) {
                    ForEach(BadgeCount.allCases, id: \.self) { Text($0.title) }
                }
                Picker("Appearance:", selection: $appearance) {
                    ForEach(AppAppearance.allCases, id: \.self) { Text($0.title) }
                }
                Toggle("Group to-dos in the Today list by project or area", isOn: $groupToday)
                    .toggleStyle(.checkbox)
            } footer: {
                Text(logModeNote)
            }
            Section {
                QuickEntryShortcutRows()
                Picker("Quick Entry saves to:", selection: $destination) {
                    ForEach(QuickEntryDestination.allCases, id: \.self) { Text($0.title) }
                }
            } header: {
                Text("Quick Entry")
            } footer: {
                Text("Opens a small window over any app to add a to-do. Type a date, #list, @tag or !deadline right in the title.")
            }
            if model.reminders.permission == .denied {
                Section {
                    LabeledContent {
                        Button("Open Notification Settings…", action: model.reminders.openNotificationSettings)
                    } label: {
                        Text("Reminders")
                        Text("Notifications are turned off for Bureau, so reminders and the badge won't appear.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .task { await model.reminders.readPermission() }
        .onChange(of: appearance) { _, new in new.apply() }
    }

    private var logModeNote: String {
        switch logMode {
        case .immediately: "Checked to-dos stay for a moment, then go to the Logbook."
        case .daily: "Checked to-dos stay in their lists until midnight."
        case .manually: "Checked to-dos stay in their lists until you choose Items › Log Completed."
        }
    }
}

private struct SyncSettings: View {
    @Environment(AppModel.self) private var model
    @State private var link = ""
    @State private var name = AppModel.suggestedDeviceName()
    @State private var error: String?
    @State private var confirmDisconnect = false
    @State private var disconnectFailed = false

    /// The pasted link has a setup code, so this Mac registers under a name and waits for approval.
    private var isInvitation: Bool {
        if case .invitation = try? SetupLink.parse(link) { true } else { false }
    }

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
                    if model.syncStatus.phase == .unauthorized {
                        linkField
                    } else if let error {
                        Text(error).foregroundStyle(.red).font(.callout)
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
            } else if let registration = model.registration {
                RegistrationSection(registration: registration)
            } else {
                Section {
                    linkField
                } header: {
                    Text("Connect to your Bureau server")
                } footer: {
                    Text("On a device that's already set up, choose Settings › Devices › Add a Device… and paste its link here. The first device, or one replacing a lost one, uses the link from scripts/deploy.sh setup-code. This Mac's token is kept in the Keychain and nowhere else.")
                }
            }
        }
        .formStyle(.grouped)
        .alert("Bureau Couldn't Disconnect", isPresented: $disconnectFailed) {
        } message: {
            Text("This Mac's token couldn't be deleted from the Keychain, so it's still connected. Try again.")
        }
        .confirmationDialog("Disconnect this Mac from the server?", isPresented: $confirmDisconnect) {
            Button("Disconnect and Erase This Mac's Copy", role: .destructive) { disconnect(erase: true) }
            Button("Disconnect, Keep the Copy") { disconnect(erase: false) }
        } message: {
            let onlyHere = model.syncStatus.unconfirmed + model.syncStatus.rejectedCount
            if onlyHere > 0 {
                Text(onlyHere == 1 ? "1 change hasn't reached the server. Erasing loses it." : "\(onlyHere) changes haven't reached the server. Erasing loses them.")
            } else {
                Text("Everything is on the server. You can connect again with a new setup link.")
            }
        }
    }

    /// Pasting a setup link: to connect, or to replace a token the server no longer accepts with a new one for this Mac.
    @ViewBuilder private var linkField: some View {
        TextField(model.connection == nil ? "Setup link" : "New setup link", text: $link, prompt: Text("bureau://connect?…"), axis: .vertical)
            .lineLimit(2...4)
            .font(.body.monospaced())
        if isInvitation, model.connection == nil {
            TextField("Name for this Mac", text: $name)
        }
        HStack {
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            Spacer()
            Button("Connect", action: connect)
                .keyboardShortcut(.defaultAction)
                .disabled(link.isEmpty)
        }
    }

    private func disconnect(erase: Bool) {
        disconnectFailed = !model.disconnect(eraseLocalData: erase)
    }

    private func connect() {
        do {
            try model.connect(link: link, name: name)
            link = ""
            error = nil
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "That isn't a valid setup link."
        }
    }
}

/// Waiting for another device to approve this Mac.
private struct RegistrationSection: View {
    @Environment(AppModel.self) private var model
    let registration: AppModel.Registration

    var body: some View {
        Section {
            switch registration {
            case .registering:
                HStack { ProgressView().controlSize(.small); Text("Registering…") }
            case .waiting(let verification, let name):
                VStack(alignment: .leading, spacing: 8) {
                    Text("Approve “\(name)” on a device that's already set up, in Settings › Devices. Check that it shows this code:")
                    Text(verification.prefix(3) + " " + verification.suffix(3))
                        .font(.system(size: 34, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityLabel("Verification code \(verification.map(String.init).joined(separator: " "))")
                    HStack { ProgressView().controlSize(.small); Text("Waiting for approval…").foregroundStyle(.secondary) }
                }
            case .failed(let message):
                Text(message).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                if case .failed = registration {
                    Button("OK", action: model.cancelRegistration).keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", action: model.cancelRegistration)
                }
            }
        } header: {
            Text("Adding this Mac")
        }
    }
}

/// Changes the server refused, in Settings and behind the sidebar's sync line: what each was and why. Something it
/// refused to create is still here, so it can move to a list this Mac syncs; other changes can be sent again where that
/// could work, or dismissed.
struct RejectedChangesSection: View {
    @Environment(AppModel.self) private var model
    @State private var changes: [RejectedChange] = []
    @State private var retryError: String?

    var body: some View {
        Section {
            ForEach(changes) { change in
                LabeledContent {
                    HStack {
                        let lists = change.kept ? model.library?.syncedLists(for: change.record.type) ?? [] : []
                        if !lists.isEmpty {
                            Menu("Move to") {
                                ForEach(lists.indices, id: \.self) { i in
                                    Button(lists[i].title.isEmpty ? "Untitled" : lists[i].title) {
                                        model.library?.refile(change.record, to: lists[i].placement)
                                    }
                                }
                            }
                            .fixedSize()
                        }
                        if change.canRetry {
                            Button("Try Again") { retry(change) }
                        }
                        if !change.text.isEmpty {
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(change.text, forType: .string)
                            }
                        }
                        if change.kept {
                            // To the Trash, not gone: this is its only copy.
                            Button("Delete") { model.library?.delete(change.record) }
                        } else {
                            Button("Dismiss") { model.dismissRejected([change.id]) }
                        }
                    }
                    .controlSize(.small)
                } label: {
                    Text(change.title.map { "\(Self.title(change)): “\($0)”" } ?? Self.title(change))
                        .lineLimit(2)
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
                let done = changes.filter { !$0.kept }
                if done.count > 1 {
                    Button("Dismiss All") { model.dismissRejected(done.map(\.id)) }
                        .controlSize(.small)
                }
            }
        } footer: {
            Text("These changes made on this Mac didn't reach the server, so they're not on your other devices.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear(perform: reload)
        .onChange(of: model.syncStatus) { reload() }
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
        case .idle where status.rejectedCount > 0, .syncing where status.rejectedCount > 0: .orange
        case .idle: status.lastSynced == nil ? .secondary : .green
        case .syncing: .blue
        case .offline: .orange
        case .unauthorized, .updateRequired: .red
        }
    }

    private func text(now: Date) -> String {
        let refused = status.rejectedCount == 0 ? nil : status.rejectedCount == 1 ? "1 change didn't sync" : "\(status.rejectedCount) changes didn't sync"
        switch status.phase {
        case .idle where refused != nil, .syncing where refused != nil: return refused!
        case .offline where refused != nil: return "Offline, " + refused!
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
