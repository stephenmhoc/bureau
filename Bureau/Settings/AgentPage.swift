import BureauCore
import BureauKit
import SwiftUI
import UniformTypeIdentifiers

/// One agent's page in Settings › Agents: whether it's connected, what it may do, how to set it up, and what it has done.
struct AgentPage: View {
    let name: String
    let admin: DeviceAdmin
    @Binding var unsaved: String?
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @State private var access = AgentAccessEditor()
    @State private var limiting: AgentInfo?
    @State private var isRevoking = false
    /// When the key last copied here leaves the clipboard.
    @State private var copied: Date?
    /// For one with a key it hasn't used, the steps are what I'm here for; before that, what it may do goes into its key.
    /// Settled when the page opens: they mustn't move away from under my finger when the key is made.
    @State private var stepsFirst: Bool
    /// What the address for agents on the web said when asked. Asked for as the page opens, so what's wrong is known
    /// before anything is copied.
    @State private var answer: AgentAddressCheck.Answer?
    /// Left, so what goes wrong is told on the list of agents.
    @State private var isLeft = false
    /// It has had the time that pasting two things takes.
    @State private var isLate = false

    init(name: String, admin: DeviceAdmin, unsaved: Binding<String?>) {
        (self.name, self.admin, _unsaved) = (name, admin, unsaved)
        let standing = AgentStanding(admin.agentList?.agents.first { $0.name == name })
        _stepsFirst = State(initialValue: standing == .waiting || standing == .noKey)
    }

    /// nil until its key is made, here or on another device.
    private var agent: AgentInfo? { admin.agentList?.agents.first { $0.name == name } }
    private var title: String { AgentStyle.name(name) }
    private var place: AgentPlace { agent?.place ?? AgentDrafts.shared[name]?.place ?? .cloud }

    var body: some View {
        let agent = agent, standing = AgentStanding(agent), address = admin.agentList?.agentAddress
        // It could only be set up for nothing.
        let place = place, isOff = place == .cloud && address == nil
        ScrollViewReader { page in
            Form {
                Section {
                    AgentHeader(title: title, about: place.whereItRuns, standing: standing)
                    if let error = admin.error ?? access.error { Text(error).foregroundStyle(Palette.due) }
                }
                if isOff, admin.makesAgents, let list = admin.agentList {
                    CloudAgentsSection(list: list, admin: admin, about: AgentPlace.cloudIsOff)
                } else if !admin.makesAgents, admin.agentList != nil {
                    Section { Text("Your server needs an update before this can be changed here.").foregroundStyle(Palette.muted) }
                }
                if place == .cloud, admin.makesAgents, let address { trouble(standing, address) }
                if stepsFirst, admin.makesAgents, !isOff { setup(agent, standing, address) }
                accessSections
                if !stepsFirst, admin.makesAgents, !isOff { setup(agent, standing, address) }
                if !isOff { AgentSkillsSection(name: name, place: place) }
                if let agent { SignInsSection(agent: agent, admin: admin); manage(agent) } else {
                    Section { Button("Remove", role: .destructive) { AgentDrafts.shared.drop([name]); dismiss() }.disabled(access.isMakingKey) }
                }
            }
            .animation(Motion.rows(reduce: reduceMotion), value: standing.isConnected)
            // What's said about the key stays in sight as what's above it grows: the copy, coming back from the agent's app, its first call.
            .task(id: KeyMoment(copied: copied, standing: standing, isActive: phase == .active, saysWrong: answer != nil)) {
                guard copied != nil, phase == .active, (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
                withAnimation(Motion.rows(reduce: reduceMotion)) { page.scrollTo(AgentKeyButton.row, anchor: .center) }
            }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .task(id: phase == .active ? app.connection?.token : nil) { if phase == .active { await admin.keepFresh(app) } }
        // Again each time I come back from the agent's own app.
        .task(id: AddressMoment(address: address, isActive: phase == .active, standing: standing)) {
            if address == nil { answer = nil }
            if place == .cloud, let address, phase == .active, !standing.isConnected { await check(address, isWaiting: standing == .waiting) }
        }
        .refreshable { await admin.reload(app) }
        .onChange(of: agent, initial: true) { old, new in
            guard let new else {
                // Revoked, here or on another device.
                if old != nil { if admin.agentList != nil { dismiss() }; return }
                access.send = nil
                access.kept = { [name] in AgentDrafts.shared.keep(name, .init(place: .cloud, access: $0)) }
                if let draft = AgentDrafts.shared[name] { access.resume(draft.access) }
                return
            }
            access.send = admin.makesAgents ? { [admin, app] in try await admin.setAccess($0, of: new, app) } : nil
            access.follow(new)
        }
        // Its first call is seconds away, so look more often.
        .onChange(of: standing, initial: true) { admin.isAdding = standing == .waiting }
        .onDisappear { (admin.isAdding, isLeft) = (false, true); access.flush() }
        .onAppear { (unsaved, isLeft) = (nil, false); access.failed = { if isLeft { unsaved = "What you last changed for \(title) wasn’t saved, so nothing about it has changed. \($0)" } } }
        .onChange(of: admin.list) { _, list in if let list { AgentRoster.shared.learn(list) } }
        .onChange(of: phase) { if phase != .active { access.flush() } }
        // From now on it could need me.
        .onChange(of: standing.isConnected) { was, now in if !was, now { Task { await AgentNotices.allow(app) } } }
        .sensoryFeedback(.success, trigger: standing.isConnected) { was, now in !was && now && agent?.createdAt.timeIntervalSinceNow ?? -.infinity > -3600 }
        .sheet(item: $limiting) { AgentLimitsSheet(agent: $0, admin: admin) }
    }

    @ViewBuilder private func setup(_ agent: AgentInfo?, _ standing: AgentStanding, _ address: String?) -> some View {
        if place == .cloud { AgentSteps(name: name, agent: agent, address: address ?? "", admin: admin, access: access, standing: standing, copied: $copied) } else { macSection }
    }

    /// What keeps it from getting through, as far as that can be told from here.
    @ViewBuilder private func trouble(_ standing: AgentStanding, _ address: String) -> some View {
        if !standing.isConnected, let problem = AgentAddressCheck.problem(answer) {
            Section { Label { Text(problem) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.star) } }
        } else if standing == .waiting, isLate {
            Section("Not Connecting?") {
                hint("Its first call comes when it’s first used, so ask \(title) what’s on your list.")
                hint("The address has to be the whole one below, ending in \(URL(string: address)?.path() ?? "/mcp").")
                if admin.canSignIn { hint("Your server’s page has to have said it’s connected to the app. If it didn’t, make a new code below and add it again.") }
                hint("A key goes in as an API key, sent as “Authorization: Bearer”, or into its prompt for secrets. If you’re not sure it was pasted, copy a new one below.")
            }
        }
    }

    private func hint(_ text: String) -> some View { Text(text).font(.subheadline).foregroundStyle(Palette.ink) }

    private func check(_ address: String, isWaiting: Bool) async {
        guard app.connection != nil else {
            #if DEBUG
            isLate = SampleAgents.mode == .waiting
            #endif
            return
        }
        if let new = await AgentAddressCheck.ask(address) { withAnimation { answer = new } }
        guard isWaiting else { return }
        try? await Task.sleep(for: .seconds(20))
        if !Task.isCancelled { withAnimation { isLate = true } }
    }

    // MARK: What it may do

    @ViewBuilder private var accessSections: some View {
        Group {
            YoursSection(access: access.access) { change in withAnimation(.snappy) { access.edit(change) } }
            Section("To-Dos") { switches(AgentMay.todos) }
            Section("Notes") { switches(AgentMay.notes) }
            Section {
                NavigationLink { AgentListsPage(title: title, access: access) } label: {
                    LabeledContent("Lists") { Text(access.scope.everything ? "All" : DeviceAdmin.scopeText(access.scope.withoutJournal, in: app.library)).lineLimit(2) }
                }
            } footer: { Text("It only gets what’s in the lists you let it see.") }
        }
        .disabled(!admin.makesAgents || access.isMakingKey)
    }

    private func switches(_ all: [AgentMay]) -> some View {
        ForEach(access.access.offered(all)) { what in
            Toggle(isOn: Binding(get: { access.access.may(what) }, set: { on in withAnimation(.snappy) { access.set(what, on) } })) {
                Text(what.title)
                Text(what.explanation)
            }
        }
    }

    /// Its key goes into a command there.
    private var macSection: some View {
        Section("Setup") {
            Label {
                Text("To connect it again or give it a new key, use Settings › Agents in Bureau on your Mac. You can change the rest here.").foregroundStyle(Palette.ink)
            } icon: { Image(systemName: "laptopcomputer").foregroundStyle(Palette.metaIcon) }
        }
    }

    // MARK: Looking after it

    @ViewBuilder private func manage(_ agent: AgentInfo) -> some View {
        Section {
            if let library = app.library, library.isWhole {
                NavigationLink("What It Did") { AgentSessionsView(agent: agent.name, library: library) }
            }
            // A server from before limits has none to set.
            if agent.limits != nil { Button { limiting = agent } label: { DisclosureRow(title: "Daily Limits") }.buttonStyle(.plain) }
        }
        Section {
            Button(agent.paused ? "Resume" : "Pause") { admin.setPaused(!agent.paused, agent, app) }
            Button("Revoke…", role: .destructive) { isRevoking = true }
                .alert("Revoke \(title)?", isPresented: $isRevoking) {
                    Button("Revoke", role: .destructive) { admin.revoke(agent, app); dismiss() }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("Its keys are deleted, every app signed in as it is signed out, and it can’t read or change anything. What it did stays.") }
        } footer: { Text(agent.paused ? "It keeps its key and sign-ins, and goes on from where it was." : "Paused, it can’t read or change anything until you resume it.") }
    }
}

private extension Scope {
    var withoutJournal: Scope { var s = self; if !everything { s.journal = false }; return s }
}

private struct AgentHeader: View {
    let title: String
    let about: String
    let standing: AgentStanding
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric private var size: CGFloat = 52

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 16))
        layout {
            AgentAvatar(name: title, size: size).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title3.weight(.semibold)).foregroundStyle(Palette.ink)
                Text(about).font(.subheadline).foregroundStyle(Palette.muted)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    light
                    Text(standing.text).contentTransition(.opacity)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(standing.isConnected ? Palette.ink : Palette.muted)
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 6)
        .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.3), value: standing)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var light: some View {
        switch standing {
        case .connected: Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.syncGreen).transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
        case .waiting: Image(systemName: "circle.dotted").symbolEffect(.rotate, options: .repeat(.continuous), isActive: !reduceMotion)
        case .paused: Image(systemName: "pause.circle.fill")
        case .noKey: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Palette.due)
        case .notSetUp: Image(systemName: "circle")
        }
    }
}

/// A row that opens a sheet, looking like those that open a page.
private struct DisclosureRow: View {
    let title: String

    var body: some View {
        HStack {
            Text(title).foregroundStyle(Palette.ink)
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
}

/// Which lists an agent sees.
private struct AgentListsPage: View {
    let title: String
    let access: AgentAccessEditor
    @Environment(AppModel.self) private var app
    @State private var choice: ScopeChoice

    init(title: String, access: AgentAccessEditor) {
        (self.title, self.access) = (title, access)
        _choice = State(initialValue: Self.choice(access.scope))
    }

    private static func choice(_ s: Scope) -> ScopeChoice { ScopeChoice(everything: s.everything, areas: s.areas, projects: s.projects, journal: s.journal, unfiled: s.unfiled) }

    var body: some View {
        let s = app.library?.snapshot ?? LibrarySnapshot()
        Form {
            Section {
                Picker("Can see", selection: $choice.everything.animation()) {
                    Text("All lists").tag(true)
                    Text("Only some lists").tag(false)
                }
                .pickerStyle(.inline).labelsHidden()
            } footer: { if let error = access.error { Text("That wasn’t saved. \(error)").foregroundStyle(Palette.due) } }
            if !choice.everything {
                Section {
                    ForEach(s.areas) { a in Toggle(a.title.isEmpty ? "Untitled Area" : a.title, isOn: has(a.id, \.areas)) }
                    ForEach(choice.projects(in: s)) { p in Toggle(p.title.isEmpty ? "Untitled Project" : p.title, isOn: has(p.id, \.projects)) }
                    Toggle("Unfiled notes and to-dos", isOn: $choice.unfiled)
                } footer: {
                    Text(access.isMissingLists ? "Choose at least one. Until then nothing changes."
                         : "Anything else is never sent to \(title)." + (choice.unfiled ? "" : " Without unfiled, it doesn’t get your Inbox, and has to put what it adds in one of these lists."))
                }
            }
        }
        .navigationTitle("Lists").navigationBarTitleDisplayMode(.inline)
        .onChange(of: choice.scope) { _, new in access.choose(new) }
        // Refused: as the server has it, not as I chose.
        .onChange(of: access.scope) { _, now in if access.error != nil, now != choice.scope { withAnimation { choice = Self.choice(now) } } }
        .onDisappear { access.leaveLists(); access.flush() }
    }

    private func has(_ id: UUID, _ set: WritableKeyPath<ScopeChoice, Set<UUID>>) -> Binding<Bool> {
        Binding(get: { choice[keyPath: set].contains(id) }, set: { on in
            withAnimation { if on { choice[keyPath: set].insert(id) } else { choice[keyPath: set].remove(id) } }
        })
    }
}

// MARK: Setting it up

private struct KeyMoment: Equatable { var copied: Date?, standing: AgentStanding, isActive: Bool, saysWrong: Bool }
private struct AddressMoment: Equatable { var address: String?, isActive: Bool, standing: AgentStanding }

/// The steps for an agent in the cloud, all of which can be done from here.
private struct AgentSteps: View {
    let name: String
    let agent: AgentInfo?
    let address: String
    let admin: DeviceAdmin
    let access: AgentAccessEditor
    let standing: AgentStanding
    @Binding var copied: Date?
    @Environment(AppModel.self) private var app
    /// On once it connects while I'm here: there may be steps left, and none may go from under my finger.
    @State private var showsAgain: Bool

    init(name: String, agent: AgentInfo?, address: String, admin: DeviceAdmin, access: AgentAccessEditor, standing: AgentStanding, copied: Binding<Date?>) {
        (self.name, self.agent, self.address, self.admin, self.access, self.standing, _copied) = (name, agent, address, admin, access, standing, copied)
        _showsAgain = State(initialValue: !standing.isConnected)
    }

    var body: some View {
        // Once it has got through, the steps are only for doing it again.
        let steps = AgentPlace.cloud.steps(address: address, signsIn: admin.canSignIn), isConnected = standing.isConnected
        if isConnected {
            Section { Toggle("Show the Setup Steps", isOn: $showsAgain.animation()) }
        }
        if !isConnected || showsAgain {
            ForEach(Array(steps.enumerated()), id: \.element.id) { i, step in
                Section {
                    Text(step.text.replacingOccurrences(of: "click ", with: "tap ")).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                    ForEach(step.contents.indices, id: \.self) { content(step.contents[$0]) }
                } header: { Text("\(i + 1). \(step.title)") }
            }
        }
    }

    @ViewBuilder private func content(_ content: AgentSetupStep.Content) -> some View {
        switch content {
        case .copy(let text, _):
            Text(text).font(.callout).foregroundStyle(Palette.muted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 24) {
                CopyButton(title: "Copy", text: text)
                Spacer(minLength: 0)
                ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up").labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 28, alignment: .trailing) }
            }
            .buttonStyle(.borderless)
        case .fields(let fields):
            ForEach(fields, id: \.name) { f in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.name).font(.subheadline).foregroundStyle(Palette.muted)
                        Text(f.value).foregroundStyle(Palette.ink).textSelection(.enabled)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    if f.copies { CopyButton(title: "Copy \(f.name)", text: f.value, isIcon: true).buttonStyle(.borderless) }
                }
            }
        case .signInCode:
            SignInCodeButton(isEnabled: !access.isMakingKey) {
                guard await access.settle() else { throw CancellationError() }
                return try await admin.makeSignInCode(name, access.access, app)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).padding(.vertical, 4)
        case .key: AgentKeyButton(name: name, agent: agent, admin: admin, access: access, goes: $copied).id(AgentKeyButton.row)
        }
    }
}

struct CopyButton: View {
    let title: String
    let text: String
    var isIcon = false
    /// When it's no use any more, and leaves the clipboard.
    var expires: Date?
    @State private var copies = 0
    @State private var justCopied = false

    var body: some View {
        Button {
            if let expires { UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [.expirationDate: expires]) } else { UIPasteboard.general.string = text }
            copies += 1
            AccessibilityNotification.Announcement("Copied").post()
            withAnimation(EditMotion.chip) { justCopied = true }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: justCopied ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace))
                if !isIcon { Text(justCopied ? "Copied" : title).contentTransition(.numericText()) }
            }
            .fontWeight(isIcon ? .regular : .medium)
            .frame(minWidth: isIcon ? 44 : nil, minHeight: 28)
        }
        .accessibilityLabel(justCopied ? "Copied" : title)
        .sensoryFeedback(.success, trigger: copies)
        .task(id: copies) {
            guard copies > 0, (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            withAnimation(EditMotion.chip) { justCopied = false }
        }
    }
}

/// Makes the agent's key and puts it on this device's clipboard, for a few minutes. It's never shown or kept.
private struct AgentKeyButton: View {
    let name: String
    let agent: AgentInfo?
    let admin: DeviceAdmin
    let access: AgentAccessEditor
    static let row = "key"

    @Environment(AppModel.self) private var app
    @State private var isMaking = false
    @State private var isAsking = false
    @State private var error: String?
    @Binding var goes: Date?

    var body: some View {
        let hasKey = agent.map { $0.keys > 0 } ?? false
        VStack(alignment: .leading, spacing: 8) {
            Button { if hasKey { isAsking = true } else { make() } } label: {
                HStack(spacing: 8) {
                    if isMaking { ProgressView() } else { Image(systemName: "key").accessibilityHidden(true) }
                    Text(hasKey ? "Copy a New Key…" : "Copy Its Key").fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .disabled(isMaking)
            .confirmationDialog("Replace \(AgentStyle.name(name))’s key?", isPresented: $isAsking, titleVisibility: .visible) {
                Button("Replace and Copy", role: .destructive, action: make)
            } message: { Text("The key it has now stops working at once.") }
            if let goes, let used = agent?.lastUsed, used > goes.addingTimeInterval(-AgentKeyClipboard.life) {
                Label("Connected. You won’t need the key again.", systemImage: "checkmark.circle.fill").font(.subheadline.weight(.medium)).foregroundStyle(Palette.ink)
                    .transition(.opacity)
            } else if let goes {
                TimelineView(.explicit([.distantPast, goes])) { context in
                    let isThere = context.date < goes
                    Label(isThere ? "Copied. Paste it within five minutes. Bureau doesn’t keep it." : "It’s no longer on the clipboard. If you didn’t paste it, copy a new one.",
                          systemImage: isThere ? "checkmark.circle.fill" : "clock")
                        .foregroundStyle(isThere ? Palette.ink : Palette.muted)
                }
                .font(.subheadline)
                .transition(.opacity)
            } else if hasKey {
                Text("It has a key already, which can’t be shown again.").font(.subheadline).foregroundStyle(Palette.muted)
            }
            if let error { Text(error).font(.subheadline).foregroundStyle(Palette.due) }
        }
        .padding(.vertical, 4)
        .animation(EditMotion.rows, value: agent?.lastUsed)
        .sensoryFeedback(.success, trigger: goes) { _, new in new != nil }
    }

    private func make() {
        (isMaking, access.isMakingKey, error) = (true, true, nil)
        Task {
            defer { (isMaking, access.isMakingKey) = (false, false) }
            do {
                // A new key has to ask for what the agent may do as the server has it.
                guard await access.settle() else { return }
                AgentKeyClipboard.copy(try await admin.makeKey(name, .cloud, access.access, app))
                withAnimation(EditMotion.rows) { goes = .now.addingTimeInterval(AgentKeyClipboard.life) }
            } catch { self.error = DeviceAdmin.describe(error) }
        }
    }
}

enum AgentKeyClipboard {
    static let life: TimeInterval = 5 * 60

    /// Only on this device, so it isn't offered to others nearby, and not for long.
    static func copy(_ key: String, to board: UIPasteboard = .general) {
        board.setItems([[UTType.utf8PlainText.identifier: key]], options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(life)])
    }
}
