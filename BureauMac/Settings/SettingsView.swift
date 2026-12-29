import BureauCore
import BureauEngine
import BureauKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var panes = SettingsPanes.shared

    var body: some View {
        TabView(selection: $panes.shown) {
            Tab("General", systemImage: "gearshape", value: SettingsPanes.Pane.general) { GeneralSettings() }
            Tab("Sync", systemImage: "arrow.triangle.2.circlepath", value: SettingsPanes.Pane.sync) { SyncSettings() }
            Tab("Devices", systemImage: "laptopcomputer.and.iphone", value: SettingsPanes.Pane.devices) { DevicesSettings() }
            Tab("Agents", systemImage: "sparkles", value: SettingsPanes.Pane.agents) { AgentsSettings() }
            Tab("Publishing", systemImage: "paperplane", value: SettingsPanes.Pane.publishing) { Form { PublishingSettings() }.formStyle(.grouped) }
        }
        // Agents has a list of its own, which reaches the edges.
        .scenePadding(panes.shown == .agents ? [] : .all)
        .frame(width: panes.shown == .agents ? AgentsSettings.width : 520, height: panes.shown == .agents ? AgentsSettings.height : nil)
        .onChange(of: model.pendingSetupLink, initial: true) { if model.pendingSetupLink != nil { panes.shown = .sync } }
    }
}

/// The tab Settings shows, which menus elsewhere can choose.
@MainActor @Observable
final class SettingsPanes {
    enum Pane { case general, sync, devices, agents, publishing }
    static let shared = SettingsPanes()
    var shown = Pane.general

    static func show(_ pane: Pane) {
        shared.shown = pane
        OpenedLinks.openSettings()
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage(GeneralPreferences.logModeKey) private var logMode: ListSession.LogMode = .immediately
    @AppStorage(GeneralPreferences.badgeKey) private var badge: BadgeCount = .today
    @AppStorage(GeneralPreferences.appearanceKey) private var appearance: AppAppearance = .automatic
    @AppStorage(GeneralPreferences.groupTodayKey) private var groupToday = false
    @AppStorage(PreferenceKeys.agentNotices) private var agentNotices = true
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
                Toggle("Notify you when an agent asks something or finishes", isOn: Binding { agentNotices && model.reminders.permission != .denied } set: { on in
                    agentNotices = on
                    if on { Task { await AgentNotices.turnOn(model) } }
                })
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
                Text("Quick Entry and Quick Note")
            } footer: {
                Text("Quick Entry opens a small window over any app to add a to-do. Type a date, #list, @tag or !deadline right in the title.")
            }
            FilingSettings()
            if model.reminders.permission == .denied {
                Section {
                    LabeledContent {
                        Button("Open Notification Settings…", action: model.reminders.openNotificationSettings)
                    } label: {
                        Text("Notifications")
                        Text("Notifications are turned off for Bureau, so reminders, agents' questions and the badge won't appear.")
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
    /// The link came from another app, not from me.
    @State private var opened: String?
    @State private var name = AppModel.suggestedDeviceName()
    @State private var error: String?
    @State private var confirmDisconnect = false
    @State private var isSendingFirst = false
    @State private var problem: String?

    /// The pasted link has a setup code, so this Mac registers under a name and waits for approval.
    private var isInvitation: Bool {
        if case .invitation = try? SetupLink.parse(link) { true } else { false }
    }

    private var server: String? {
        switch try? SetupLink.parse(link) {
        case .connection(let c): c.serverURL.host()
        case .invitation(let i): i.serverURL.host()
        case nil: nil
        }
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
                        Button("Disconnect…", role: .destructive) { model.saveEdits(); confirmDisconnect = true }.disabled(isSendingFirst)
                    }
                }
            } else if let failure = model.failure {
                Section {
                    Text(failure)
                    HStack {
                        Button("Try Again", action: model.reopen)
                        Spacer()
                        Button("Disconnect…", role: .destructive) { model.saveEdits(); confirmDisconnect = true }.disabled(isSendingFirst)
                    }
                } header: {
                    Text("Bureau can’t open")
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
        // A setup link opened in another app is only put in the field.
        .onChange(of: model.pendingSetupLink, initial: true) {
            guard let new = model.pendingSetupLink else { return }
            (link, opened, error, model.pendingSetupLink) = (new, new, nil, nil)
        }
        .alert("Bureau Couldn't Disconnect", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
        } message: {
            Text(problem ?? "")
        }
        .confirmationDialog("Disconnect this Mac from the server?", isPresented: $confirmDisconnect) {
            if model.canSendFirst { Button("Send Everything First", action: sendFirst) }
            Button("Disconnect and Erase This Mac's Copy", role: .destructive) { disconnect(erase: true) }
            if model.publishing.keepsBlogs {
                Button("Disconnect, Erase, and Remove Blogs", role: .destructive) { if removeBlogs() { disconnect(erase: true) } }
            }
            Button("Disconnect, Keep the Copy") { disconnect(erase: false) }
        } message: {
            Text(model.disconnectWarning)
        }
    }

    /// Then asks again, saying what's left.
    private func sendFirst() {
        isSendingFirst = true
        Task { await model.sendFirst(); isSendingFirst = false; confirmDisconnect = true }
    }

    /// Pasting a setup link: to connect, or to replace a token the server no longer accepts with a new one for this Mac.
    @ViewBuilder private var linkField: some View {
        TextField(model.connection == nil ? "Setup link" : "New setup link", text: $link, prompt: Text("bureau://connect?…"), axis: .vertical)
            .lineLimit(2...4)
            .font(.body.monospaced())
        if link == opened {
            Text(server.map { "Another app opened this link. It connects this Mac to \($0), which would get everything you write here. Connect only if that’s your server." } ?? "Another app opened this link, and it isn’t a valid setup link.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        if isInvitation, model.connection == nil {
            TextField("Name for this Mac", text: $name)
        }
        HStack {
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            Spacer()
            Button("Connect", action: connect)
                // Not by Return for a link I didn't paste.
                .keyboardShortcut(link == opened ? nil : .defaultAction)
                .disabled(link.isEmpty)
        }
    }

    private func removeBlogs() -> Bool {
        do { try model.publishing.removeAllSites(); return true } catch { problem = AppModel.blogsProblem; return false }
    }

    private func disconnect(erase: Bool) {
        if !model.disconnect(eraseLocalData: erase) { problem = model.disconnectProblem }
    }

    private func connect() {
        do {
            try model.connect(link: link, name: name)
            (link, opened) = ("", nil)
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
                    Text(VerificationCode.display(verification))
                        .font(.system(size: 34, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityLabel(VerificationCode.spoken(verification))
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
                                NSPasteboard.general.setMarkdown(change.text)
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
                    Text(change.heading)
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
}
