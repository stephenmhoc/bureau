import AppKit
import BureauCore
import BureauKit
import SwiftUI

/// Settings › Devices: the devices and agents that can reach the server, registrations waiting for approval, and
/// adding a device with a setup code. Only an owner device (one with the whole library) may manage them; the server
/// enforces that, and this pane says so when it refuses.
struct DevicesSettings: View {
    @Environment(AppModel.self) private var model
    @State private var admin = DeviceAdmin()
    @State private var adding = false
    @State private var approving: PendingDeviceInfo?
    @State private var revokingDevice: DeviceInfo?
    @State private var revokingAgent: AgentInfo?
    @State private var limiting: AgentInfo?

    var body: some View {
        Form {
            if !model.hasDevices {
                Section {
                    Text("Connect this Mac to your server in the Sync tab first.").foregroundStyle(.secondary)
                }
            } else {
                if let error = admin.error {
                    Section { Text(error).foregroundStyle(.red) }
                }
                if !admin.pending.isEmpty {
                    Section("Waiting for Approval") {
                        ForEach(admin.pending) { p in PendingRow(pending: p, approve: { approving = p }, decline: { admin.decline(p, model) }) }
                    }
                }
                Section {
                    if let list = admin.list {
                        ForEach(list.devices) { d in
                            DeviceRow(device: d, isThisMac: d.id == list.you, scopeText: DeviceAdmin.scopeText(d.scope, in: model.library)) { revokingDevice = d }
                        }
                    } else if admin.error == nil {
                        HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(.secondary) }
                    }
                } header: {
                    HStack {
                        Text("Devices")
                        Spacer()
                        Button("Add a Device…") { adding = true }
                            .controlSize(.small)
                            .disabled(admin.list == nil)
                    }
                }
                if let agents = admin.list?.agents, !agents.isEmpty {
                    Section("Agents") {
                        ForEach(agents) { a in AgentRow(agent: a, scopeText: DeviceAdmin.scopeText(a.scope, in: model.library), limit: { limiting = a }) { revokingAgent = a } }
                    }
                }
                // With the list, since only a device that may see it can change this.
                if admin.list != nil, let library = model.library { AgentTimeZoneSection(library: library) }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $limiting) { AgentLimitsSheet(agent: $0, admin: admin) }
        // Polls while the pane is open, so a device registering elsewhere shows up for approval.
        .task(id: model.connection?.token) {
            await admin.watch(model)
        }
        .onChange(of: adding) { admin.isAdding = adding }
        .sheet(isPresented: $adding) {
            AddDeviceSheet(pending: admin.pending) { p in
                adding = false
                approving = p
            }
        }
        .sheet(item: $approving) { p in
            ApproveSheet(pending: p, library: model.library) { name, scope in
                try await admin.approve(p, name: name, scope: scope, model)
            }
        }
        .confirmationDialog("Revoke \(revokingDevice?.name ?? "")?", isPresented: present($revokingDevice)) {
            Button("Revoke", role: .destructive) { if let d = revokingDevice { admin.revoke(d, model) } }
        } message: {
            Text("It stops syncing at once. Its own copy stays on it until it's erased there; to use it again, add it again.")
        }
        .confirmationDialog("Revoke \(revokingAgent?.name ?? "")?", isPresented: present($revokingAgent)) {
            Button("Revoke", role: .destructive) { if let a = revokingAgent { admin.revoke(a, model) } }
        } message: {
            Text("Its keys are deleted and it can't read or change anything. What it did stays in History.")
        }
    }

    private func present<T>(_ item: Binding<T?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

private struct DeviceRow: View {
    let device: DeviceInfo
    let isThisMac: Bool
    let scopeText: String
    let revoke: () -> Void

    var body: some View {
        LabeledContent {
            if isThisMac {
                Text("This Mac").foregroundStyle(.secondary)
            } else {
                Button("Revoke…", role: .destructive, action: revoke).controlSize(.small)
            }
        } label: {
            Label {
                Text(device.name)
                Text("\(scopeText) · \(DeviceAdmin.lastSeen(isThisMac ? Date() : device.lastSeen))")
            } icon: {
                Image(systemName: DeviceAdmin.symbol(device.platform))
            }
        }
    }
}

private struct AgentRow: View {
    let agent: AgentInfo
    let scopeText: String
    let limit: () -> Void
    let revoke: () -> Void

    var body: some View {
        LabeledContent {
            HStack {
                // A server from before limits has none to set.
                if agent.limits != nil { Button("Limits…", action: limit) }
                Button("Revoke…", role: .destructive, action: revoke)
            }
            .controlSize(.small)
        } label: {
            Label {
                HStack(spacing: 6) {
                    Text(agent.name)
                    if agent.paused { Text("Paused").font(.caption).foregroundStyle(.orange) }
                }
                Text("\(scopeText) · \(agent.permissions.count) permissions · \(DeviceAdmin.lastSeen(agent.lastUsed, prefix: "Last used"))")
            } icon: {
                Image(systemName: "sparkles")
            }
        }
    }
}

private struct PendingRow: View {
    let pending: PendingDeviceInfo
    let approve: () -> Void
    let decline: () -> Void

    var body: some View {
        LabeledContent {
            HStack {
                Button("Decline", action: decline)
                Button("Approve…", action: approve).buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        } label: {
            Label {
                Text(pending.name)
                Text("Code \(VerificationCode.display(pending.verification)) · asked " + pending.createdAt.formatted(.relative(presentation: .named)))
            } icon: {
                Image(systemName: DeviceAdmin.symbol(pending.platform))
            }
        }
    }
}

/// Makes a setup code and shows it as text, a QR code and a link to paste on the new device. New registrations show
/// up underneath as they arrive.
private struct AddDeviceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let pending: [PendingDeviceInfo]
    let review: (PendingDeviceInfo) -> Void

    @State private var invite: InviteResponse?
    @State private var error: String?
    @State private var copied = false
    /// Registrations already waiting when the sheet opened, so only new ones are offered here.
    @State private var earlier: Set<UUID>?

    private var link: String? {
        guard let invite, let c = model.connection else { return nil }
        return Invitation(serverURL: c.serverURL, keyConfig: c.keyConfig, code: invite.code).link
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("Add a Device").font(.title2.bold())
            if let invite, let link {
                Text("On the new device, open Bureau's settings and paste this link, or scan the code with the iPhone app.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let qr = QRCode.image(for: link) {
                    Image(qr, scale: 1, label: Text("QR code for the setup link"))
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 180, height: 180)
                }
                Text(SetupCode.display(invite.code))
                    .font(.system(size: 22, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                HStack {
                    Button(copied ? "Copied" : "Copy Link") {
                        // Clipboard managers leave what's marked this way out of their history (nspasteboard.org).
                        let item = NSPasteboardItem()
                        item.setString(link, forType: .string)
                        for mark in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"] {
                            item.setString("", forType: .init(mark))
                        }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([item])
                        copied = true
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let left = max(0, Int(invite.expiresAt.timeIntervalSince(context.date)))
                        HStack {
                            Text(left > 0 ? "Works once, for \(left / 60):\(String(format: "%02d", left % 60))" : "Expired")
                                .monospacedDigit()
                                .foregroundStyle(left > 0 ? Color.secondary : Color.red)
                            if left == 0 { Button("New Code") { Task { await makeCode() } } }
                        }
                    }
                }
                let arrived = pending.filter { !(earlier ?? []).contains($0.id) }
                if arrived.isEmpty {
                    HStack { ProgressView().controlSize(.small); Text("Waiting for the device to register…").foregroundStyle(.secondary) }
                } else {
                    ForEach(arrived) { p in
                        HStack {
                            Text("\(p.name) is asking to join, with code \(VerificationCode.display(p.verification)).")
                            Button("Review…") { review(p) }.buttonStyle(.borderedProminent)
                        }
                    }
                }
            } else if let error {
                Text(error).foregroundStyle(.red)
            } else {
                ProgressView()
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 440)
        .task {
            earlier = Set(pending.map(\.id))
            await makeCode()
        }
    }

    private func makeCode() async {
        copied = false
        do { invite = try await model.adminClient().invite() } catch {
            invite = nil
            self.error = DeviceAdmin.describe(error)
        }
    }
}

/// Approving a registration: check the code, name it, and choose what it can see.
private struct ApproveSheet: View {
    @Environment(\.dismiss) private var dismiss
    let pending: PendingDeviceInfo
    let library: Library?
    let approve: (String, Scope) async throws -> Void

    @State private var name = ""
    @State private var choice = ScopeChoice()
    @State private var error: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    LabeledContent("Its code") {
                        Text(VerificationCode.display(pending.verification))
                            .font(.system(.title, design: .monospaced).weight(.semibold))
                    }
                    TextField("Name", text: $name)
                } footer: {
                    Text("Approve only if the new device shows exactly this code.")
                }
                Section("What it can see") {
                    Picker("Scope", selection: $choice.everything) {
                        Text("Everything").tag(true)
                        Text("Only some lists").tag(false)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    if !choice.everything {
                        let snapshot = library?.snapshot ?? LibrarySnapshot()
                        ForEach(snapshot.areas) { area in
                            Toggle(area.title.isEmpty ? "Untitled Area" : area.title, isOn: member(area.id, of: $choice.areas))
                        }
                        ForEach(choice.projects(in: snapshot)) { project in
                            Toggle(project.title.isEmpty ? "Untitled Project" : project.title, isOn: member(project.id, of: $choice.projects))
                                .padding(.leading, project.area == nil ? 0 : 16)
                        }
                        Toggle("Journal", isOn: $choice.journal)
                        Toggle("Unfiled notes and to-dos (Inbox, Today without a list)", isOn: $choice.unfiled)
                        if !choice.unfiled {
                            Text(choice.unfiledNote)
                                .foregroundStyle(.secondary)
                                .font(.callout)
                        }
                    }
                }
                if !choice.everything {
                    Section {
                        Text("Records outside its scope are never sent to it. It can't add or approve other devices.")
                            .foregroundStyle(.secondary)
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Approve") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || !DeviceName.isValid(name))
            }
            .padding()
        }
        .frame(width: 460, height: choice.everything ? 360 : 560)
        .onAppear { name = pending.name }
    }

    private func member(_ id: UUID, of set: Binding<Set<UUID>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(id) }, set: { on in
            if on { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
        })
    }

    private func submit() {
        working = true
        Task {
            do {
                try await approve(name, choice.scope)
                dismiss()
            } catch {
                self.error = DeviceAdmin.describeApproval(error)
            }
            working = false
        }
    }
}
