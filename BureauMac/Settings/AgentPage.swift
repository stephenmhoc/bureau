import AppKit
import BureauCore
import BureauKit
import SwiftUI

/// One agent in Settings › Agents: what it may do, how to connect it, whether it has got through, and what it did.
struct AgentPage: View {
    static let oldServer = "Your server is from before agents could be set up here. Update it, and this page will work."

    let entry: AgentsSettings.Entry
    let admin: DeviceAdmin
    let library: Library
    @Environment(AppModel.self) private var app
    @State private var access: AgentAccessDraft
    @State private var sender = AccessSender()
    @State private var isMakingKey = false
    @State private var error: String?
    /// The part whose Copy was clicked last, which says so for a moment.
    @State private var copied: String?
    @State private var asksToReplaceKey: AgentSetupStep.KeyForm?
    @State private var asksToRevoke = false
    @State private var isLimiting = false
    @State private var showsWork = false

    init(entry: AgentsSettings.Entry, admin: DeviceAdmin, library: Library) {
        (self.entry, self.admin, self.library) = (entry, admin, library)
        _access = State(initialValue: Self.access(entry.name, entry.info))
    }

    /// As the server has it, or as I'd left it before there was a key.
    static func access(_ name: String, _ info: AgentInfo?) -> AgentAccessDraft {
        info.map { AgentAccessDraft($0) } ?? AgentAccessDraft(AgentDrafts.shared[name]?.access ?? .standard)
    }

    private var info: AgentInfo? { entry.info }
    private var standing: AgentStanding { AgentStanding(info) }
    private var isOff: Bool { entry.place == .cloud && admin.list?.agentAddress == nil }
    private var canChange: Bool { admin.canMakeAgents }

    private var steps: [AgentSetupStep] { entry.place.steps(address: admin.list?.agentAddress, signsIn: admin.canSignIn) }

    private var isConnected: Bool { if case .connected = standing { true } else { false } }

    /// From now on it could need me.
    private func connected(_ was: Bool, _ now: Bool) {
        if !was, now { Task { await AgentNotices.allow(app) } }
    }

    var body: some View {
        Form {
            Section { header.onChange(of: isConnected, connected) }
            if let error = error ?? admin.refused[entry.name] ?? admin.error { Section { Text(error).foregroundStyle(.red) } }
            if !canChange { Section { Label(Self.oldServer, systemImage: "arrow.down.circle") } }
            if info == nil {
                Section {
                    Picker("Where it runs", selection: Binding(get: { entry.place }, set: { AgentDrafts.shared.keep(entry.name, .init(place: $0, access: access.access)) })) {
                        ForEach(AgentPlace.allCases) { Text($0.title).tag($0) }
                    }
                }
                .disabled(isMakingKey)
            }
            accessSections.disabled(!canChange || isMakingKey)
            if canChange {
                if isOff {
                    if let list = admin.list { CloudAgentsSection(list: list, admin: admin, about: AgentPlace.cloudIsOff) }
                } else {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { i, step in stepSection(i + 1, step) }
                }
            }
            statusSection
            if let info { SignInsSection(agent: info, admin: admin) }
            AgentSkillsSection(name: entry.name, place: entry.place)
        }
        .formStyle(.grouped)
        #if DEBUG
        .defaultScrollAnchor(UserDefaults.standard.bool(forKey: "BureauSampleEnd") ? .bottom : .top)
        #endif
        .onChange(of: info) { _, new in if !sender.isSending { take(new) } }
        .sheet(isPresented: $isLimiting) { if let info { AgentLimitsSheet(agent: info, admin: admin) } }
        .sheet(isPresented: $showsWork) { AgentWorkSheet(agent: entry.name, library: library) }
        #if DEBUG
        .onAppear { if UserDefaults.standard.bool(forKey: "BureauSampleDid") { showsWork = true } }
        #endif
        .confirmationDialog("Make a new key for \(entry.title)?", isPresented: present($asksToReplaceKey), presenting: asksToReplaceKey) { form in
            Button("Make a New Key") { makeKey(form) }
        } message: { _ in
            Text("The key it has now stops working at once. Give it the new one to connect it again.")
        }
        .confirmationDialog("Revoke \(entry.title)?", isPresented: $asksToRevoke) {
            Button("Revoke", role: .destructive) { if let info { admin.revoke(info, app) } }
        } message: {
            Text("Its key is deleted, every app signed in as it is signed out, and it can’t read or change anything. What it did stays.")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            AgentTile(name: entry.name, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.title2.bold())
                Text(entry.place.whereItRuns).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            // Up here too: Status is below the steps, and out of sight while following them.
            if info != nil {
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    if standing == .waiting { ProgressView().controlSize(.mini) } else { Circle().fill(dot).frame(width: 8, height: 8) }
                    Text(AgentsSettings.brief(standing)).font(.callout).foregroundStyle(.secondary)
                }
                .fixedSize()
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    // MARK: What it may do

    @ViewBuilder private var accessSections: some View {
        YoursSection(access: access.access) { access.edit($0); save() }
        Section("To-Dos") { switches(AgentMay.todos) }
        Section("Notes") { switches(AgentMay.notes) }
        Section("Lists") {
            Picker("Lists it sees", selection: Binding(get: { access.choice.everything }, set: { access.seesEverything($0, in: library.snapshot); save() })) {
                Text("All of them").tag(true)
                Text("Only some").tag(false)
            }
            if !access.choice.everything {
                ScopeToggles(choice: Binding(get: { access.choice }, set: { access.choose($0); save() }), snapshot: library.snapshot)
                if let why = nothingSeen { Text(why).foregroundStyle(.secondary).font(.callout) }
            }
        }
    }

    private func switches(_ all: [AgentMay]) -> some View {
        ForEach(access.access.offered(all)) { what in
            Toggle(isOn: Binding(get: { access.access.may(what) }, set: { access.set(what, $0); save() })) {
                Text(what.title)
                Text(what.explanation)
            }
        }
    }

    private var nothingSeen: String? {
        let c = access.choice
        return c.areas.isEmpty && c.projects.isEmpty && !c.unfiled ? "It sees no to-dos or notes until you choose a list." : nil
    }

    /// One change at a time, the latest last, so quick clicks can't arrive out of order. A new agent's is kept until its key is made.
    private func save() {
        guard info != nil else { return AgentDrafts.shared.keep(entry.name, .init(place: entry.place, access: access.access)) }
        (sender.unsent, error) = (access, nil)
        guard !sender.isSending else { return }
        sender.isSending = true
        Task { [sender] in
            while let next = sender.unsent, let agent = admin.list?.agents.first(where: { $0.name == entry.name }) {
                sender.unsent = nil
                do { try await admin.setAccess(next.access, of: agent, app) } catch {
                    (self.error, sender.unsent) = (DeviceAdmin.describe(error), nil)
                }
            }
            (sender.isSending, sender.unsent) = (false, nil)
            // What the server has now, whatever came of it.
            take(admin.list?.agents.first { $0.name == entry.name })
        }
    }

    /// Only if it's another, or the lists chosen before "All of them" would be forgotten.
    private func take(_ new: AgentInfo?) {
        if let new, access.matches(new) { return }
        access = Self.access(entry.name, new)
    }

    // MARK: Setting it up

    private func stepSection(_ number: Int, _ step: AgentSetupStep) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(number)").font(.system(size: 11, weight: .bold)).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 19, height: 19).background(Circle().fill(Palette.pill))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(step.title).fontWeight(.semibold)
                        Text(step.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(step.contents.indices, id: \.self) { i in content(step.contents[i], id: "\(step.id) \(i)").padding(.leading, 27) }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder private func content(_ content: AgentSetupStep.Content, id: String) -> some View {
        switch content {
        case .copy(let text, let whom):
            if let whom { Text(whom).fontWeight(.medium).padding(.bottom, -5) }
            HStack(alignment: .top, spacing: 10) {
                Text(verbatim: text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 2)
                copyButton(text, id: id)
            }
            .padding(.leading, 11).padding([.vertical, .trailing], 8)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.pill))
        case .fields(let fields):
            // Not a Grid, which counts a wrapped value as one line and cuts off what's below.
            VStack(alignment: .leading, spacing: 7) {
                ForEach(fields, id: \.name) { f in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(f.name).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
                        Text(verbatim: f.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if f.copies { Spacer(minLength: 0); copyButton(f.value, id: id + f.name) }
                    }
                }
            }
        case .signInCode:
            SignInCodeButton(isEnabled: !isMakingKey) {
                // The access it's to have goes first, as for a key.
                while sender.isSending { try? await Task.sleep(for: .milliseconds(50)) }
                return try await admin.makeSignInCode(entry.name, access.access, app)
            }
        case .key(let form):
            HStack(spacing: 10) {
                Button(copied == id ? "Copied" : info.map { $0.keys > 0 } ?? false ? "Make a New Key and Copy It…" : "Make a Key and Copy It") {
                    if let info, info.keys > 0 { asksToReplaceKey = form } else { makeKey(form) }
                }
                .disabled(isMakingKey)
                // As long as it's on the clipboard.
                .task(id: copied) {
                    guard copied == id else { return }
                    try? await Task.sleep(for: .seconds(300))
                    if !Task.isCancelled, copied == id { copied = nil }
                }
                if isMakingKey { ProgressView().controlSize(.small) }
                else if copied == id { Text("It isn’t shown again, so paste it within five minutes.").foregroundStyle(.secondary) }
            }
        }
    }

    private func copyButton(_ text: String, id: String) -> some View {
        Button(copied == id ? "Copied" : "Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = id
        }
        .controlSize(.small)
        .task(id: copied) {
            guard copied == id else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled, copied == id { copied = nil }
        }
    }

    /// Straight to the pasteboard: the key is never shown, and nothing here keeps it.
    private func makeKey(_ form: AgentSetupStep.KeyForm) {
        (isMakingKey, error, copied) = (true, nil, nil)
        let board = NSPasteboard.general, before = board.changeCount
        Task {
            // One replaced keeps the access the list has, so that has to be the latest.
            while sender.isSending { try? await Task.sleep(for: .milliseconds(50)) }
            // The access it was to have didn't get there, and the page says so.
            guard error == nil else { return isMakingKey = false }
            let connected = app.connection
            do {
                let key = try await admin.makeKey(entry.name, entry.place, access.access, app)
                guard let connection = app.connection, connection.token == connected?.token else { throw AppModel.ConnectError.notConnected }
                // Something copied meanwhile is what the next ⌘V should paste, not a key.
                if board.changeCount == before {
                    board.setSecret(form == .link ? AgentSetupLink.make(server: connection, key: key) : key, onlyHere: true, for: .seconds(300))
                    copied = keyPart
                } else { error = "You copied something else while the key was being made, so it wasn’t copied. Make a new one." }
            } catch { self.error = DeviceAdmin.describe(error) }
            isMakingKey = false
        }
    }

    /// The id of the step part with the key's button.
    private var keyPart: String? {
        for step in steps {
            if let i = step.contents.firstIndex(where: { if case .key = $0 { true } else { false } }) { return "\(step.id) \(i)" }
        }
        return nil
    }

    // MARK: How it's going

    private var statusSection: some View {
        Section {
            HStack(spacing: 8) {
                switch standing {
                case .waiting: ProgressView().controlSize(.small)
                default: Circle().fill(dot).frame(width: 9, height: 9)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(standing.text).fontWeight(.medium)
                    ForEach(Self.hints(info, isOff: isOff), id: \.self) { Text($0).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 8)
            }
            .accessibilityElement(children: .combine)
            if let info {
                HStack(spacing: 8) {
                    Button("What It Did…") { showsWork = true }
                    // A server from before limits has none to set.
                    if info.limits != nil { Button("Limits…") { isLimiting = true } }
                    Button(info.paused ? "Resume" : "Pause") { admin.setPaused(!info.paused, info, app) }
                        .help(info.paused ? "Let it read and change things again" : "Stop it for now, and keep its key and sign-ins")
                    Spacer()
                    Button("Revoke…", role: .destructive) { asksToRevoke = true }
                }
            } else {
                Button("Remove", role: .destructive) { AgentDrafts.shared.drop([entry.name]) }.disabled(isMakingKey)
            }
        } header: { Text("Status") }
    }

    /// What's in its way, and what to do about it.
    static func hints(_ info: AgentInfo?, isOff: Bool) -> [String] {
        guard let info, !info.paused else { return [] }
        if isOff { return ["It can’t get through while the address for cloud agents is off."] }
        var out: [String] = []
        switch AgentStanding(info) {
        case .noKey: out.append("Make a new \(info.place == .cloud ? "code or key" : "one") above, and give it that.")
        case .waiting:
            out.append(info.place == .cloud ? "This changes by itself. If it doesn’t, check that the address and the code or the whole key were put in, then ask it to list its Bureau tools. If you’ve lost the code or key, make a new one."
                       : "This changes by itself. If it doesn’t, run its command above again: that repairs it. If you’ve lost the key, make a new one.")
        default: break
        }
        if let expires = info.expiresAt, info.keys > 0 { out.append("Its key works until \(expires.formatted(date: .abbreviated, time: .omitted)).") }
        if let today = info.today, today.blockedSuggestions + today.blockedNeedsYou + today.blockedNotes > 0 {
            out.append("It reached a daily limit today, so some of what it tried was refused.")
        }
        return out
    }

    private var dot: Color {
        switch standing {
        case .connected: isOff ? .orange : Palette.syncGreen
        case .paused, .noKey: .orange
        case .notSetUp, .waiting: Palette.checkBorder
        }
    }

    private func present<T>(_ item: Binding<T?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

/// A change of access on its way to the server. Apart from the page, so going to another doesn't drop it.
private final class AccessSender {
    /// The latest, which a newer one replaces.
    var unsent: AgentAccessDraft?
    var isSending = false
}

/// The areas, projects and unfiled things a device or an agent may see.
struct ScopeToggles: View {
    @Binding var choice: ScopeChoice
    let snapshot: LibrarySnapshot

    var body: some View {
        ForEach(snapshot.areas) { area in
            Toggle(area.title.isEmpty ? "Untitled Area" : area.title, isOn: member(area.id, of: $choice.areas))
        }
        ForEach(choice.projects(in: snapshot)) { project in
            Toggle(project.title.isEmpty ? "Untitled Project" : project.title, isOn: member(project.id, of: $choice.projects))
                .padding(.leading, project.area == nil ? 0 : 16)
        }
        Toggle("Unfiled notes and to-dos (Inbox, Today without a list)", isOn: $choice.unfiled)
    }

    private func member(_ id: UUID, of set: Binding<Set<UUID>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(id) }, set: { on in
            if on { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
        })
    }
}

/// Copies something, and says so for a moment.
struct CopyButton: View {
    let title: String
    let text: String
    /// When it's no use any more, and leaves the clipboard.
    var expires: Date
    @State private var copies = 0
    @State private var justCopied = false

    var body: some View {
        Button {
            NSPasteboard.general.setSecret(text, for: .seconds(max(0, expires.timeIntervalSinceNow)))
            (copies, justCopied) = (copies + 1, true)
            AccessibilityNotification.Announcement("Copied").post()
        } label: {
            Label(justCopied ? "Copied" : title, systemImage: justCopied ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace))
        }
        .controlSize(.small)
        .task(id: copies) {
            guard copies > 0, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            justCopied = false
        }
    }
}

extension NSPasteboard {
    /// Clipboard managers leave what's marked this way out of their history (nspasteboard.org).
    /// - Parameters:
    ///   - onlyHere: not on my other devices, which share the clipboard.
    ///   - time: how long to leave it there at most, unless something else is copied.
    func setSecret(_ text: String, onlyHere: Bool = false, for time: Duration? = nil) {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        for mark in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"] { item.setString("", forType: .init(mark)) }
        if onlyHere { prepareForNewContents(with: .currentHostOnly) } else { clearContents() }
        writeObjects([item])
        guard let time else { return }
        let mine = changeCount
        let quits = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if NSPasteboard.general.changeCount == mine { NSPasteboard.general.clearContents() } }
        }
        Task {
            try? await Task.sleep(for: time)
            NotificationCenter.default.removeObserver(quits)
            if changeCount == mine { clearContents() }
        }
    }
}
