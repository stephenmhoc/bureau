import AppKit
import BureauCore
import BureauKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Settings › Devices: the devices and agents that can reach the server, registrations waiting for approval, and
/// adding a device with a setup code. Only an owner device (one with the whole library) may manage them; the server
/// enforces that, and this pane says so when it refuses.
struct DevicesSettings: View {
    @Environment(AppModel.self) private var model
    @State private var list: DeviceListResponse?
    @State private var error: String?
    @State private var adding = false
    @State private var approving: PendingDeviceInfo?
    @State private var revokingDevice: DeviceInfo?
    @State private var revokingAgent: AgentInfo?

    var body: some View {
        Form {
            if model.connection == nil {
                Section {
                    Text("Connect this Mac to your server in the Sync tab first.").foregroundStyle(.secondary)
                }
            } else {
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
                if let pending = list?.pending, !pending.isEmpty {
                    Section("Waiting for Approval") {
                        ForEach(pending) { p in PendingRow(pending: p, approve: { approving = p }, decline: { decline(p) }) }
                    }
                }
                Section {
                    if let list {
                        ForEach(list.devices) { d in
                            DeviceRow(device: d, isThisMac: d.id == list.you, scopeText: scopeText(d.scope)) { revokingDevice = d }
                        }
                    } else if error == nil {
                        HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(.secondary) }
                    }
                } header: {
                    HStack {
                        Text("Devices")
                        Spacer()
                        Button("Add a Device…") { adding = true }
                            .controlSize(.small)
                            .disabled(list == nil)
                    }
                }
                if let agents = list?.agents, !agents.isEmpty {
                    Section("Agents") {
                        ForEach(agents) { a in AgentRow(agent: a, scopeText: scopeText(a.scope)) { revokingAgent = a } }
                    }
                }
            }
        }
        .formStyle(.grouped)
        // Polls while the pane is open, so a device registering elsewhere shows up for approval.
        .task(id: model.connection?.token) {
            guard model.connection != nil else { return }
            while !Task.isCancelled, let wait = await reload() {
                try? await Task.sleep(for: max(wait, .seconds(adding ? 2 : 5)))
            }
        }
        .sheet(isPresented: $adding) {
            AddDeviceSheet(pending: list?.pending ?? []) { p in
                adding = false
                approving = p
            }
        }
        .sheet(item: $approving) { p in
            ApproveSheet(pending: p, library: model.library) { name, scope in
                try await model.adminClient().approve(ApproveRequest(registration: p.id, scope: scope, name: name))
                await reload()
            }
        }
        .confirmationDialog("Revoke \(revokingDevice?.name ?? "")?", isPresented: present($revokingDevice)) {
            Button("Revoke", role: .destructive) { if let d = revokingDevice { revoke(d) } }
        } message: {
            Text("It stops syncing at once. Its own copy stays on it until it's erased there; to use it again, add it again.")
        }
        .confirmationDialog("Revoke \(revokingAgent?.name ?? "")?", isPresented: present($revokingAgent)) {
            Button("Revoke", role: .destructive) { if let a = revokingAgent { revoke(a) } }
        } message: {
            Text("Its keys are deleted and it can't read or change anything. What it did stays in History.")
        }
    }

    private func present<T>(_ item: Binding<T?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    /// Returns how long to leave the server alone at least, or nil when asking again won't change its answer.
    @discardableResult
    private func reload() async -> Duration? {
        do {
            let fresh = try await model.adminClient().devices()
            if fresh != list { list = fresh }
            error = nil
            return .zero
        } catch {
            self.error = Self.describe(error)
            switch error {
            case SealedClient.Failure.server(let status, _) where status == 401 || status == 403: return nil
            case SealedClient.Failure.rateLimited(let after): return .seconds(after ?? 30)
            default: return .zero
            }
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action(); await reload() } catch { self.error = Self.describe(error) }
        }
    }

    private func decline(_ p: PendingDeviceInfo) { run { try await model.adminClient().deny(registration: p.id) } }
    private func revoke(_ d: DeviceInfo) { run { try await model.adminClient().revoke(device: d.id) } }
    private func revoke(_ a: AgentInfo) { run { try await model.adminClient().revoke(agent: a.name) } }

    static func describe(_ error: Error) -> String {
        switch error {
        case SealedClient.Failure.server(let status, let message) where status == 403:
            return message == "only a device with the whole library can manage devices"
                ? "Only a device with your whole library can manage devices. Use one of those."
                : "The server refused: \(message ?? "forbidden")."
        case SealedClient.Failure.server(_, let message):
            return "The server refused: \(message ?? "unknown error")."
        case SealedClient.Failure.rateLimited:
            return "The server asked Bureau to slow down. Try again in a moment."
        default:
            return "Can't reach the server."
        }
    }

    private func scopeText(_ scope: Scope) -> String {
        if scope.everything { return "Whole library" }
        let library = model.library?.snapshot
        var parts: [String] = []
        parts += scope.areas.compactMap { id in library?.areas.first { $0.id == id }?.title }.sorted()
        parts += scope.projects.compactMap { id in library?.projects.first { $0.id == id }?.title }.sorted()
        let unknown = scope.areas.count + scope.projects.count - parts.count
        if unknown > 0 { parts.append(unknown == 1 ? "1 other list" : "\(unknown) other lists") }
        if scope.journal { parts.append("Journal") }
        if scope.unfiled { parts.append("Unfiled") }
        return parts.isEmpty ? "Nothing" : parts.joined(separator: ", ")
    }
}

private func platformSymbol(_ platform: DevicePlatform?) -> String {
    switch platform {
    case .mac: "laptopcomputer"
    case .iphone: "iphone"
    case .cli: "terminal"
    case nil: "desktopcomputer"
    }
}

private func lastSeenText(_ date: Date?, prefix: String = "Last seen") -> String {
    guard let date else { return "Never connected" }
    if Date().timeIntervalSince(date) < 120 { return "\(prefix) just now" }
    return "\(prefix) " + date.formatted(.relative(presentation: .named))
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
                Text("\(scopeText) · \(lastSeenText(isThisMac ? Date() : device.lastSeen))")
            } icon: {
                Image(systemName: platformSymbol(device.platform))
            }
        }
    }
}

private struct AgentRow: View {
    let agent: AgentInfo
    let scopeText: String
    let revoke: () -> Void

    var body: some View {
        LabeledContent {
            Button("Revoke…", role: .destructive, action: revoke).controlSize(.small)
        } label: {
            Label {
                HStack(spacing: 6) {
                    Text(agent.name)
                    if agent.paused { Text("Paused").font(.caption).foregroundStyle(.orange) }
                }
                Text("\(scopeText) · \(agent.permissions.count) permissions · \(lastSeenText(agent.lastUsed, prefix: "Last used"))")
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
                Image(systemName: platformSymbol(pending.platform))
            }
        }
    }
}

enum VerificationCode {
    /// `123 456`.
    static func display(_ code: String) -> String { code.count == 6 ? code.prefix(3) + " " + code.suffix(3) : code }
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
                    Image(nsImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 180, height: 180)
                        .accessibilityLabel("QR code for the setup link")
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
            self.error = DevicesSettings.describe(error)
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
    @State private var everything = true
    @State private var areas: Set<UUID> = []
    @State private var projects: Set<UUID> = []
    @State private var journal = false
    @State private var unfiled = false
    @State private var error: String?
    @State private var working = false

    private var scope: Scope {
        everything ? .all : Scope(areas: areas, projects: projects, journal: journal, unfiled: unfiled)
    }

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
                    Picker("Scope", selection: $everything) {
                        Text("Everything").tag(true)
                        Text("Only some lists").tag(false)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    if !everything {
                        let snapshot = library?.snapshot
                        ForEach(snapshot?.areas ?? []) { area in
                            Toggle(area.title.isEmpty ? "Untitled Area" : area.title, isOn: member(area.id, of: $areas))
                        }
                        ForEach((snapshot?.projects ?? []).filter { $0.isOpen && ($0.area.map { !areas.contains($0) } ?? true) }) { project in
                            Toggle(project.title.isEmpty ? "Untitled Project" : project.title, isOn: member(project.id, of: $projects))
                                .padding(.leading, project.area == nil ? 0 : 16)
                        }
                        Toggle("Journal", isOn: $journal)
                        Toggle("Unfiled notes and to-dos (Inbox, Today without a list)", isOn: $unfiled)
                        if !unfiled {
                            Text(areas.isEmpty && projects.isEmpty
                                ? "Without Unfiled or a list, nothing made on this device can sync."
                                : "Without Unfiled, this device doesn't get your Inbox, and new to-dos made on it with no list go to its first list instead.")
                                .foregroundStyle(.secondary)
                                .font(.callout)
                        }
                    }
                }
                if !everything {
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
        .frame(width: 460, height: everything ? 360 : 560)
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
                try await approve(name, scope)
                dismiss()
            } catch SealedClient.Failure.server(let status, _) where status == 409 {
                error = "Another device already has that name."
            } catch SealedClient.Failure.server(let status, _) where status == 404 {
                error = "This registration lapsed. Ask the device to start again."
            } catch {
                self.error = DevicesSettings.describe(error)
            }
            working = false
        }
    }
}

/// QR codes for setup links, drawn by Core Image.
enum QRCode {
    static func image(for text: String, scale: CGFloat = 8) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
