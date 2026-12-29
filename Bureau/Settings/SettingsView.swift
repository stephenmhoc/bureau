import BureauCore
import BureauEngine
import BureauKit
import SwiftUI

/// Settings, from the Lists screen.
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PreferenceKeys.logMode) private var logMode: ListSession.LogMode = .immediately
    @AppStorage(BadgeCount.key) private var badge: BadgeCount = .today
    @AppStorage(PreferenceKeys.appearance) private var appearance: AppAppearance = .automatic
    @AppStorage(PreferenceKeys.groupToday) private var groupToday = false
    @AppStorage(PreferenceKeys.agentNotices) private var agentNotices = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink { SyncSettings() } label: {
                        LabeledContent("Sync") {
                            if app.failure != nil { Text("Can’t open") } else if app.connection == nil { Text("Not connected") } else { SyncStatusLabel(status: app.syncStatus).labelStyle(DotLabelStyle()) }
                        }
                    }
                    NavigationLink("Devices") { DevicesView() }.disabled(!app.hasDevices)
                    NavigationLink("Agents") { AgentsView() }.disabled(!app.hasDevices)
                    NavigationLink("Publishing") {
                        Form { PublishingSettings() }.navigationTitle("Publishing").navigationBarTitleDisplayMode(.inline)
                    }
                }
                Section {
                    Picker("Move to Logbook", selection: $logMode) {
                        ForEach(ListSession.LogMode.allCases, id: \.self) { Text($0.title) }
                    }
                    Toggle("Group Today by project or area", isOn: $groupToday)
                } footer: {
                    Text(logModeNote)
                }
                FilingSettings()
                Section {
                    Picker("Badge count", selection: $badge) { ForEach(BadgeCount.allCases, id: \.self) { Text($0.title) } }
                    Picker("Appearance", selection: $appearance) { ForEach(AppAppearance.allCases, id: \.self) { Text($0.title) } }
                    if SidebarOrder.shared.arrangement != .init() { Button("Reset List Order") { SidebarOrder.shared.reset() } }
                }
                Section {
                    Toggle("Agents can notify you", isOn: Binding { agentNotices && app.reminders.permission != .denied } set: { on in
                        agentNotices = on
                        if on { Task { await AgentNotices.turnOn(app) } }
                    })
                } footer: {
                    Text("When one asks you something or finishes what you gave it. You can answer from the notification.")
                }
                if app.reminders.permission == .denied {
                    Section {
                        Button("Open Notification Settings", action: app.reminders.openNotificationSettings)
                    } footer: {
                        Text("Notifications are turned off for Bureau, so reminders, agents’ questions and the badge won’t appear.")
                    }
                }
                Section {} footer: {
                    Text(Self.version).frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .environment(\.showFromSettings, ShowFromSettings(leave: dismiss))
        .task { await app.reminders.readPermission() }
        // The badge needs the same permission as reminders, so choosing one asks.
        .onChange(of: badge) { _, new in
            if new != .none, app.reminders.permission != .denied { Task { await Badge.allow(); await app.reminders.readPermission() } }
        }
        // An opened setup link is asked about over the lists.
        .onChange(of: app.pendingSetupLink) { if app.pendingSetupLink != nil { dismiss() } }
        .preferredColorScheme(appearance.colorScheme)
    }

    private var logModeNote: String {
        switch logMode {
        case .immediately: "Checked to-dos stay for a moment, then go to the Logbook."
        case .daily: "Checked to-dos stay in their lists until midnight."
        case .manually: "Checked to-dos stay in their lists until you choose Log Completed from a list’s ••• menu."
        }
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        return "Bureau \(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }
}

extension AppAppearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .automatic: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// The sync line's dot, small and close beside its text.
struct DotLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 7) { configuration.icon; configuration.title }
    }
}

/// The server, how syncing is going, what it refused, and disconnecting.
private struct SyncSettings: View {
    @Environment(AppModel.self) private var app
    @State private var error: String?
    @State private var confirmsDisconnect = false
    @State private var isSendingFirst = false
    @State private var problem: String?

    var body: some View {
        Form {
            if let c = app.connection {
                Section {
                    LabeledContent("Server", value: c.serverURL.host() ?? c.serverURL.absoluteString)
                    LabeledContent(thisDevice.capitalizedFirst, value: c.deviceName)
                    LabeledContent("Status") { SyncStatusLabel(status: app.syncStatus).labelStyle(DotLabelStyle()) }
                    if app.syncStatus.unconfirmed > 0 { LabeledContent("Waiting to send", value: "\(app.syncStatus.unconfirmed)") }
                } footer: {
                    Text("Every request is sealed to this server’s key before it leaves \(thisDevice), so the network in between sees only ciphertext.")
                }
                if app.syncStatus.phase == .unauthorized {
                    Section {
                        PasteButton(payloadType: String.self) { strings in Task { @MainActor in renew(strings.first ?? "") } }
                        if let error { Text(error).foregroundStyle(Palette.due) }
                    } footer: {
                        Text("Copy a new setup link for “\(c.deviceName)” and paste it here to go on syncing.")
                    }
                }
                if app.syncStatus.rejectedCount > 0 { RefusedChanges() }
                Section {
                    if app.syncStatus.phase == .unauthorized || app.syncStatus.phase == .updateRequired {
                        Button("Try Again", action: app.restartSync)
                    } else {
                        Button("Sync Now", action: app.syncNow)
                    }
                    disconnectButton
                }
            } else if let failure = app.failure {
                Section {
                    Button("Try Again", action: app.reopen)
                    disconnectButton
                } header: { Text("Bureau can’t open") } footer: { Text(failure) }
            } else {
                Text("These to-dos aren’t connected to a server.").foregroundStyle(.secondary)
            }
        }
        .alert("Bureau Couldn’t Disconnect", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {} message: { Text(problem ?? "") }
        .navigationTitle("Sync").navigationBarTitleDisplayMode(.inline)
    }

    private var disconnectButton: some View {
        Button(isSendingFirst ? "Sending…" : "Disconnect…", role: .destructive) { app.saveEdits(); confirmsDisconnect = true }
            .disabled(isSendingFirst)
            .confirmationDialog("Disconnect \(thisDevice) from the server?", isPresented: $confirmsDisconnect, titleVisibility: .visible) {
                if app.canSendFirst { Button("Send Everything First", action: sendFirst) }
                Button("Disconnect and Erase the Copy Here", role: .destructive) { disconnect(erase: true) }
                if app.publishing.keepsBlogs {
                    Button("Disconnect, Erase, and Remove Blogs", role: .destructive) { if removeBlogs() { disconnect(erase: true) } }
                }
                Button("Disconnect, Keep the Copy") { disconnect(erase: false) }
            } message: { Text(app.disconnectWarning) }
    }

    /// Then asks again, saying what's left.
    private func sendFirst() {
        isSendingFirst = true
        Task { await app.sendFirst(); isSendingFirst = false; confirmsDisconnect = true }
    }

    private func removeBlogs() -> Bool {
        do { try app.publishing.removeAllSites(); return true } catch { problem = AppModel.blogsProblem; return false }
    }

    private func disconnect(erase: Bool) { 
        guard app.disconnect(eraseLocalData: erase) else { problem = app.disconnectProblem; return }
        AgentRoster.shared.forget()
        AgentDrafts.shared.forget()
        if erase { AgentReplies.forget(); HouseRulesDraft.kept = nil }
    }

    /// A new token for this same device.
    private func renew(_ link: String) {
        do { try app.connect(setupLink: link); error = nil } catch { self.error = AppModel.describe(connecting: error) }
    }
}

/// Changes the server refused: what each was and why. Something it refused to create is still here, so it can move to
/// a list this device syncs; other changes can be sent again where that could work, or dismissed.
private struct RefusedChanges: View {
    @Environment(AppModel.self) private var app
    @State private var changes: [RejectedChange] = []
    @State private var error: String?

    var body: some View {
        Section {
            ForEach(changes) { change in
                Menu { actions(change) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(change.heading).foregroundStyle(Palette.ink).lineLimit(2)
                            Text(change.reason + " " + change.made.formatted(.relative(presentation: .named)))
                                .font(.subheadline).foregroundStyle(Palette.muted)
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: "ellipsis").foregroundStyle(Palette.metaIcon)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if let error { Text(error).foregroundStyle(Palette.due) }
            let done = changes.filter { !$0.kept }
            if done.count > 1 { Button("Dismiss All") { app.dismissRejected(done.map(\.id)) } }
        } header: {
            Text("Refused by the server")
        } footer: {
            Text("These changes made on \(thisDevice) didn’t reach the server, so they’re not on your other devices.")
        }
        .onChange(of: app.syncStatus, initial: true) { changes = app.rejectedChanges() }
    }

    @ViewBuilder private func actions(_ change: RejectedChange) -> some View {
        let lists = change.kept ? app.library?.syncedLists(for: change.record.type) ?? [] : []
        if !lists.isEmpty {
            Menu("Move To", systemImage: "arrow.right") {
                ForEach(lists.indices, id: \.self) { i in
                    Button(lists[i].title.isEmpty ? "Untitled" : lists[i].title) { app.library?.refile(change.record, to: lists[i].placement) }
                }
            }
        }
        if change.canRetry { Button("Try Again", systemImage: "arrow.clockwise") { retry(change) } }
        if !change.text.isEmpty { Button("Copy Text", systemImage: "doc.on.doc") { UIPasteboard.general.setMarkdown(change.text) } }
        if change.kept {
            // To the Trash, not gone: this is its only copy.
            Button("Delete", systemImage: "trash", role: .destructive) { app.library?.delete(change.record) }
        } else {
            Button("Dismiss", systemImage: "xmark") { app.dismissRejected([change.id]) }
        }
    }

    private func retry(_ change: RejectedChange) {
        Task {
            do { try await app.retryRejected(change.id); error = nil } catch { self.error = "This change can’t be sent again." }
            changes = app.rejectedChanges()
        }
    }
}
