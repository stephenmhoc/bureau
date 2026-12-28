import BureauCore
import BureauKit
import SwiftUI
import UniformTypeIdentifiers

/// One agent's page in Settings › Agents: whether it's connected, what it may do, how to set it up, and what it has done.
struct AgentPage: View {
    let kind: AgentKind
    /// The one shown. nil until one of this kind is made.
    @State var name: String?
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
    /// It has had the time that pasting two things takes.
    @State private var isLate = false
    /// A step to change to that would do away with its own mix.
    @State private var replacingMix: AgentAccess?

    init(kind: AgentKind, name: String?, admin: DeviceAdmin, unsaved: Binding<String?>) {
        (self.kind, self.admin, _unsaved) = (kind, admin, unsaved)
        _name = State(initialValue: name)
        let standing = AgentStanding(admin.agentList?.agents.first { $0.name == name })
        _stepsFirst = State(initialValue: standing == .waiting || standing == .noKey)
    }

    /// Also one that another device has made meanwhile, whose key mustn't be replaced without asking.
    private var agent: AgentInfo? { admin.agentList?.agents.first { a in name.map { a.name == $0 } ?? (kind != .other && a.setupKind == kind) } }
    private var title: String { (name ?? agent?.name).map(AgentStyle.name) ?? kind.title }

    var body: some View {
        let agent = agent, standing = AgentStanding(agent), address = admin.agentList?.agentAddress
        // It could only be set up for nothing.
        let isOff = kind.isRemote && address == nil
        Form {
            Section {
                AgentHeader(title: title, about: kind == .other && agent != nil ? "Uses a key made for it." : kind.whereItRuns, standing: standing)
                if let error = admin.error ?? access.error { Text(error).foregroundStyle(Palette.due) }
            }
            if isOff, admin.makesAgents, let list = admin.agentList {
                CloudAgentsSection(list: list, admin: admin, about: kind.addressIsOff)
            } else if !admin.makesAgents, admin.agentList != nil {
                Section { Text("Your server needs an update before this can be changed here.").foregroundStyle(Palette.muted) }
            }
            if kind.isRemote, admin.makesAgents, let address { trouble(standing, address) }
            if stepsFirst, admin.makesAgents, !isOff { setup(agent, standing, address) }
            // On the Mac the choice is made there, with the key.
            if agent != nil || kind.isRemote && !isOff { accessSections(agent) }
            if !stepsFirst, admin.makesAgents, !isOff { setup(agent, standing, address) }
            if !isOff { AgentSkillsSection(kind: kind) }
            if let agent { manage(agent) }
        }
        .animation(Motion.rows(reduce: reduceMotion), value: standing.isConnected)
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .task(id: phase == .active ? app.connection?.token : nil) { if phase == .active { await admin.keepFresh(app) } }
        // Again each time I come back from the agent's own app.
        .task(id: AddressMoment(address: address, isActive: phase == .active, standing: standing)) {
            if address == nil { answer = nil }
            if kind.isRemote, let address, phase == .active, !standing.isConnected { await check(address, isWaiting: standing == .waiting) }
        }
        .refreshable { await admin.reload(app) }
        .onChange(of: agent, initial: true) { _, new in
            guard let new else {
                access.send = nil
                access.kept = { AgentDrafts.shared.keep(draftName, $0) }
                if let c = app.connection { AgentDrafts.shared.use(server: c.serverURL.absoluteString) }
                if let draft = AgentDrafts.shared[draftName] { access.resume(draft) }
                return
            }
            AgentDrafts.shared.drop([draftName])
            access.send = admin.makesAgents ? { [admin, app] in try await admin.setAccess($0, scope: $1, of: new, app) } : nil
            access.follow(new)
        }
        // Its first call is seconds away, so look more often.
        .onChange(of: standing, initial: true) { admin.isAdding = standing == .waiting }
        .onDisappear { admin.isAdding = false; access.flush() }
        .onAppear { unsaved = nil; access.failed = { unsaved = "What you last changed for \(title) wasn’t saved, so nothing about it has changed. \($0)" } }
        .onChange(of: admin.list) { _, list in if let list { AgentRoster.shared.learn(list) } }
        .onChange(of: phase) { if phase != .active { access.flush() } }
        // From now on it could need me.
        .onChange(of: standing.isConnected) { was, now in if !was, now { Task { await AgentNotices.allow(app) } } }
        .sensoryFeedback(.success, trigger: standing.isConnected) { was, now in !was && now && agent?.createdAt.timeIntervalSinceNow ?? -.infinity > -3600 }
        .sheet(item: $limiting) { AgentLimitsSheet(agent: $0, admin: admin) }
    }

    /// Another agent has no name until its key is made, and there can be one of those at a time.
    private var draftName: String { kind == .other ? "" : kind.agentName }

    @ViewBuilder private func setup(_ agent: AgentInfo?, _ standing: AgentStanding, _ address: String?) -> some View {
        if kind.isRemote { AgentSteps(kind: kind, name: $name, agent: agent, address: address ?? "", admin: admin, access: access, standing: standing, copied: $copied) } else { macSection(agent) }
    }

    /// What keeps it from getting through, as far as that can be told from here.
    @ViewBuilder private func trouble(_ standing: AgentStanding, _ address: String) -> some View {
        if !standing.isConnected, let problem = AgentAddressCheck.problem(answer) {
            Section { Label { Text(problem) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.star) } }
        } else if standing == .waiting, isLate {
            Section("Not Connecting?") {
                hint("Its first call comes when it’s first used, so ask \(kind.title) what’s on your list.")
                hint("The address has to be the whole one below, ending in \(URL(string: address)?.path() ?? "/mcp").")
                hint(kind == .muse ? "The key goes only into Muse’s secure prompt. There’s nowhere to sign in." : "The key goes in as an API key, sent as “Authorization: Bearer”. There’s nowhere to sign in.")
                hint("If you’re not sure the key was pasted, copy a new one below and use that instead.")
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

    @ViewBuilder private func accessSections(_ agent: AgentInfo?) -> some View {
        let canChange = admin.makesAgents
        Section {
            ForEach(AgentAccess.allCases) { step in
                ChoiceRow(title: step.title, detail: step.explanation, isOn: access.step == step) {
                    if access.step == nil { replacingMix = step } else { withAnimation(.snappy) { access.choose(step) } }
                }
            }
            if access.step == nil {
                ChoiceRow(title: "Its own mix", detail: AgentMix.text(access.permissions), isOn: true) {}
                    .confirmationDialog("Change to \(replacingMix?.title ?? "")?", isPresented: Binding(get: { replacingMix != nil }, set: { if !$0 { replacingMix = nil } }),
                                        titleVisibility: .visible, presenting: replacingMix) { step in
                        Button("Change to \(step.title)") { withAnimation(.snappy) { access.choose(step) } }
                    } message: { _ in Text("What \(title) may do was set on the server, piece by piece. That can’t be put back from here.") }
            }
        } header: { Text("What It May Do") }
        .disabled(!canChange)
        Section {
            NavigationLink { AgentListsPage(title: title, access: access) } label: {
                LabeledContent("Lists") { Text(access.scope.everything ? "All" : DeviceAdmin.scopeText(access.scope.withoutJournal, in: app.library)).lineLimit(2) }
            }
            Toggle("Reads the Journal", isOn: Binding(get: { access.readsJournal }, set: { access.setJournal(.readJournal, $0) }))
        } header: { Text("What It Sees") } footer: {
            if let who = kind.whoCanRead { Text(who + " It only gets what you let it see here.") }
        }
        .disabled(!canChange)
        Section {
            Toggle("Writes in the Journal", isOn: Binding(get: { access.writesJournal }, set: { access.setJournal(.writeJournal, $0) }))
        } footer: { Text("It adds entries of its own to the Agent Journal, and can change only those.") }
        .disabled(!canChange)
    }

    private func macSection(_ agent: AgentInfo?) -> some View {
        Section {
            Label {
                Text(agent == nil ? "In Bureau on your Mac, open Settings › Agents and choose \(kind.title). Its steps are pasted in Terminal there."
                     : "To connect it again or give it a new key, use Settings › Agents in Bureau on your Mac. You can change the rest here.")
                    .foregroundStyle(Palette.ink)
            } icon: { Image(systemName: "laptopcomputer").foregroundStyle(Palette.metaIcon) }
        } header: { Text(agent == nil ? "Set It Up on Your Mac" : "Setup") }
        footer: { if agent == nil { Text("Once it’s connected it shows here too, and you can change what it may do from either.") } }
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
                } message: { Text("Its keys are deleted and it can’t read or change anything. What it did stays.") }
        } footer: { Text(agent.paused ? "It keeps its key, and goes on from where it was." : "Paused, it can’t read or change anything until you resume it.") }
    }
}

private extension Scope {
    var withoutJournal: Scope { var s = self; if !everything { s.journal = false }; return s }
}

/// What a mix of permissions that's none of the steps comes to, in words.
enum AgentMix {
    static func text(_ p: Set<Permission>) -> String {
        let words: [(Permission, String)] = [
            (.readTodos, "reads your to-dos"), (.readNotes, "reads your notes"), (.suggestTodos, "suggests to-dos"), (.addTodos, "adds to-dos and projects"),
            (.completeTodos, "does the to-dos you give it"), (.flagNeedsYou, "can ask you things"), (.tidyLists, "dates, tags and files your to-dos"),
            (.writeNotes, "writes notes"), (.editMyNotes, "edits your notes"), (.publish, "publishes"),
        ]
        let has = words.filter { p.contains($0.0) }.map(\.1)
        guard !has.isEmpty else { return "Nothing." }
        let all = has.formatted(.list(type: .and))
        return all.prefix(1).uppercased() + all.dropFirst() + "."
    }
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

private struct ChoiceRow: View {
    let title: String
    let detail: String
    let isOn: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Palette.ink)
                    Text(detail).font(.subheadline).foregroundStyle(Palette.muted)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Palette.textButton)
                    .scaleEffect(isOn ? 1 : 0.4).opacity(isOn ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: isOn) { _, now in now }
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
        .onDisappear { access.leaveLists() }
    }

    private func has(_ id: UUID, _ set: WritableKeyPath<ScopeChoice, Set<UUID>>) -> Binding<Bool> {
        Binding(get: { choice[keyPath: set].contains(id) }, set: { on in
            withAnimation { if on { choice[keyPath: set].insert(id) } else { choice[keyPath: set].remove(id) } }
        })
    }
}

// MARK: Setting it up

private struct AddressMoment: Equatable { var address: String?, isActive: Bool, standing: AgentStanding }

/// The steps for an agent in the cloud, all of which can be done from here.
private struct AgentSteps: View {
    let kind: AgentKind
    @Binding var name: String?
    let agent: AgentInfo?
    let address: String
    let admin: DeviceAdmin
    let access: AgentAccessEditor
    let standing: AgentStanding
    @Binding var copied: Date?
    /// On once it connects while I'm here: there may be steps left, and none may go from under my finger.
    @State private var showsAgain: Bool

    init(kind: AgentKind, name: Binding<String?>, agent: AgentInfo?, address: String, admin: DeviceAdmin, access: AgentAccessEditor, standing: AgentStanding, copied: Binding<Date?>) {
        (self.kind, _name, self.agent, self.address, self.admin, self.access, self.standing, _copied) = (kind, name, agent, address, admin, access, standing, copied)
        _showsAgain = State(initialValue: !standing.isConnected)
    }

    var body: some View {
        // Once it has got through, the steps are only for doing it again.
        let steps = kind.steps(address: address), isConnected = standing.isConnected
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
        case .copy(let text):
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
        case .key: AgentKeyButton(kind: kind, name: $name, agent: agent, admin: admin, access: access, goes: $copied)
        }
    }
}

struct CopyButton: View {
    let title: String
    let text: String
    var isIcon = false
    @State private var copies = 0
    @State private var justCopied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copies += 1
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
            guard copies > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            withAnimation(EditMotion.chip) { justCopied = false }
        }
    }
}

/// Makes the agent's key and puts it on this device's clipboard, for a few minutes. It's never shown or kept.
private struct AgentKeyButton: View {
    let kind: AgentKind
    @Binding var name: String?
    let agent: AgentInfo?
    let admin: DeviceAdmin
    let access: AgentAccessEditor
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
            .confirmationDialog("Replace \(kind.title)’s key?", isPresented: $isAsking, titleVisibility: .visible) {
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
        (isMaking, error) = (true, nil)
        Task {
            defer { isMaking = false }
            do {
                // A new key has to ask for what the agent may do as the server has it.
                await access.settle()
                let its = agent?.name ?? name ?? kind.agentName
                AgentKeyClipboard.copy(try await admin.makeKey(kind, name: its, permissions: access.permissions, scope: access.scope, app))
                withAnimation(EditMotion.rows) { goes = .now.addingTimeInterval(AgentKeyClipboard.life); name = its }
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
