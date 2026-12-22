import BureauCore
import BureauKit
import SwiftUI

/// Settings › Devices: what can reach the server, what's waiting for approval, and adding a device.
struct DevicesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
    @State private var admin = DeviceAdmin()
    @State private var isAdding = false
    @State private var approving: PendingDeviceInfo?
    @State private var revoking: Revocable?
    @State private var limiting: AgentInfo?

    private enum Revocable {
        case device(DeviceInfo), agent(AgentInfo)

        var name: String { switch self { case .device(let d): d.name; case .agent(let a): a.name } }
        var consequence: String {
            switch self {
            case .device: "It stops syncing at once. Its own copy stays on it until it’s erased there; to use it again, add it again."
            case .agent: "Its keys are deleted and it can’t read or change anything. What it did stays in History."
            }
        }
    }

    var body: some View {
        Form {
            if let error = admin.error { Text(error).foregroundStyle(Palette.due) }
            if !admin.pending.isEmpty {
                Section("Waiting for approval") {
                    ForEach(admin.pending) { p in
                        Button { approving = p } label: {
                            row(p.name, "Code \(VerificationCode.display(p.verification))", DeviceAdmin.symbol(p.platform)) {
                                Text("Review").fontWeight(.semibold)
                            }
                        }
                        .swipeActions { Button("Decline", role: .destructive) { admin.decline(p, app) } }
                    }
                }
            }
            if let list = admin.list {
                Section {
                    ForEach(list.devices) { d in
                        let isThis = d.id == list.you
                        row(d.name, "\(DeviceAdmin.scopeText(d.scope, in: app.library)), \(DeviceAdmin.lastSeen(isThis ? .now : d.lastSeen).lowercasedFirst)",
                            DeviceAdmin.symbol(d.platform)) {
                            if isThis { Text(thisDevice.capitalizedFirst).foregroundStyle(.secondary) } else { more(d.name) { EmptyView() } revoke: { revoking = .device(d) } }
                        }
                    }
                } header: { Text("Devices") }
                if !list.agents.isEmpty {
                    Section("Agents") {
                        ForEach(list.agents) { a in
                            row(a.name + (a.paused ? " (paused)" : ""),
                                "\(DeviceAdmin.scopeText(a.scope, in: app.library)), \(DeviceAdmin.lastSeen(a.lastUsed, prefix: "Last used").lowercasedFirst)", "sparkles") {
                                more(a.name) {
                                    // A server from before limits has none to set.
                                    if a.limits != nil { Button("Daily Limits…", systemImage: "gauge.with.dots.needle.33percent") { limiting = a } }
                                } revoke: { revoking = .agent(a) }
                            }
                        }
                    }
                }
                if let library = app.library { AgentTimeZoneSection(library: library) }
            } else if admin.error == nil {
                HStack(spacing: 10) { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Devices").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add a Device", systemImage: "plus") { isAdding = true }.disabled(admin.list == nil)
            }
        }
        // Only while it's on screen: a request iOS cuts off in the background would come back as an error.
        .task(id: phase == .active ? app.connection?.token : nil) { if phase == .active { await admin.watch(app) } }
        .refreshable { await admin.reload(app) }
        .onChange(of: isAdding) { admin.isAdding = isAdding }
        .sheet(isPresented: $isAdding) { AddDeviceView(admin: admin) }
        .sheet(item: $limiting) { AgentLimitsSheet(agent: $0, admin: admin) }
        .sheet(item: $approving) { p in 
            NavigationStack {
                ApproveView(pending: p, admin: admin) { approving = nil }
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { approving = nil } } }
            }
        }
        .alert("Revoke \(revoking?.name ?? "")?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), presenting: revoking) { r in
            Button("Revoke", role: .destructive) {
                switch r {
                case .device(let d): admin.revoke(d, app)
                case .agent(let a): admin.revoke(a, app)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.consequence) }
    }

    private func more(_ name: String, @ViewBuilder _ items: () -> some View, revoke: @escaping () -> Void) -> some View {
        Menu { items(); Button("Revoke…", systemImage: "xmark.circle", role: .destructive, action: revoke) } label: {
            Image(systemName: "ellipsis").foregroundStyle(Palette.metaIcon).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("More for \(name)")
    }

    private func row(_ title: String, _ detail: String, _ symbol: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Palette.metaIcon).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Palette.ink)
                Text(detail).font(.subheadline).foregroundStyle(Palette.muted)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            trailing()
        }
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

/// Makes a setup code, shown as a QR code and a link, then takes me through approving the device that used it.
private struct AddDeviceView: View {
    let admin: DeviceAdmin
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var invite: InviteResponse?
    @State private var link = ""
    @State private var qr: CGImage?
    @State private var error: String?
    /// Registrations already waiting when this opened, so only new ones are offered here.
    @State private var earlier: Set<UUID> = []
    @State private var approving: PendingDeviceInfo?

    private var arrived: [PendingDeviceInfo] { admin.pending.filter { !earlier.contains($0.id) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let invite {
                        code(invite)
                    } else if let error {
                        Problem(error)
                        Button("Try Again") { Task { await makeCode() } }.frame(minHeight: 44)
                    } else {
                        ProgressView().padding(.top, 80)
                    }
                }
                .frame(maxWidth: 420).padding(24).frame(maxWidth: .infinity)
            }
            .background(Palette.pane.ignoresSafeArea())
            .navigationTitle("Add a Device").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", role: .close) { dismiss() } } }
            .navigationDestination(isPresented: Binding(get: { approving != nil }, set: { if !$0 { approving = nil } })) {
                if let approving { ApproveView(pending: approving, admin: admin) { dismiss() } }
            }
        }
        .task {
            earlier = Set(admin.pending.map(\.id))
            await makeCode()
        }
    }

    @ViewBuilder private func code(_ invite: InviteResponse) -> some View {
        Text("Scan this in Bureau on the new device, or send it the link.")
            .foregroundStyle(Palette.muted).multilineTextAlignment(.center)
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = max(0, Int(invite.expiresAt.timeIntervalSince(context.date)))
            VStack(spacing: 12) {
                if left > 0 {
                    if let qr {
                        // Always dark on white, which every camera reads.
                        Image(qr, scale: 1, label: Text("QR code for the setup link")).interpolation(.none).resizable().scaledToFit()
                            .padding(16).background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.white))
                            .frame(maxWidth: 260)
                            .padding(.bottom, 8)
                    }
                    Text("Works once, for \(left / 60):\(String(format: "%02d", left % 60))").monospacedDigit().foregroundStyle(Palette.muted)
                        .accessibilityLabel("Works once, for \(Duration.seconds(left).formatted(.units(allowed: [.minutes, .seconds], width: .wide)))")
                } else {
                    Text("This code has expired.").foregroundStyle(Palette.due)
                    Button("New Code") { Task { await makeCode() } }.frame(minHeight: 44)
                }
            }
        }
        // Not in the countdown, which would take an open share sheet away with it.
        ShareLink(item: link) { Label("Send Link", systemImage: "square.and.arrow.up").frame(minHeight: 44) }
        ForEach(arrived) { p in
            BigButton("Review “\(p.name)”") { approving = p }
        }
        if arrived.isEmpty {
            HStack(spacing: 10) { ProgressView(); Text("Waiting for the device…").foregroundStyle(Palette.muted) }
        }
    }

    private func makeCode() async {
        error = nil
        do {
            let new = try await app.adminClient().invite()
            guard let c = app.connection else { return }
            link = Invitation(serverURL: c.serverURL, keyConfig: c.keyConfig, code: new.code).link
            qr = QRCode.image(for: link)
            invite = new
        } catch {
            invite = nil
            self.error = DeviceAdmin.describe(error)
        }
    }
}

/// Approving a registration: check the code, name it, and choose what it can see.
private struct ApproveView: View {
    let pending: PendingDeviceInfo
    let admin: DeviceAdmin
    let done: () -> Void
    @Environment(AppModel.self) private var app
    @State private var name: String
    @State private var choice = ScopeChoice()
    @State private var error: String?
    @State private var isWorking = false

    init(pending: PendingDeviceInfo, admin: DeviceAdmin, done: @escaping () -> Void) {
        self.pending = pending
        self.admin = admin
        self.done = done
        _name = State(initialValue: pending.name)
    }

    var body: some View {
        Form {
            Section {
                Text(VerificationCode.display(pending.verification))
                    .font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit()
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .accessibilityLabel(VerificationCode.spoken(pending.verification))
                LabeledContent("Name") {
                    TextField("Name", text: $name).multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            } footer: {
                Text("Approve only if the new device shows exactly this code.")
            }
            Section {
                Picker("Can see", selection: $choice.everything.animation()) {
                    Text("Everything").tag(true)
                    Text("Only some lists").tag(false)
                }
                if !choice.everything {
                    let s = app.library?.snapshot ?? LibrarySnapshot()
                    ForEach(s.areas) { a in Toggle(a.title.isEmpty ? "Untitled Area" : a.title, isOn: member(a.id, of: $choice.areas)) }
                    ForEach(choice.projects(in: s)) { p in Toggle(p.title.isEmpty ? "Untitled Project" : p.title, isOn: member(p.id, of: $choice.projects)) }
                    Toggle("Journal", isOn: $choice.journal)
                    Toggle("Unfiled notes and to-dos", isOn: $choice.unfiled)
                }
            } footer: {
                if !choice.everything {
                    Text("Anything else is never sent to it, and it can’t add or approve other devices." + (choice.unfiled ? "" : " " + choice.unfiledNote))
                }
            }
            if let error { Text(error).foregroundStyle(Palette.due) }
            Section {
                Button("Decline", role: .destructive) { act { try await admin.decline(pending, app) } }.disabled(isWorking)
            }
        }
        .navigationTitle("Approve Device").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Approve") { act { try await admin.approve(pending, name: name, scope: choice.scope, app) } }.disabled(isWorking || !DeviceName.isValid(name))
            }
        }
    }

    private func member(_ id: UUID, of set: Binding<Set<UUID>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(id) }, set: { on in
            if on { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
        })
    }

    private func act(_ action: @escaping () async throws -> Void) {
        isWorking = true
        Task {
            do { try await action(); done() } catch { self.error = DeviceAdmin.describeApproval(error) }
            isWorking = false
        }
    }
}
