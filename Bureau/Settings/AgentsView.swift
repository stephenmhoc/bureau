import BureauCore
import BureauKit
import SwiftUI

extension EnvironmentValues {
    /// Leaves Settings for something in the library.
    @Entry var showFromSettings = ShowFromSettings()
}

struct ShowFromSettings {
    var leave: DismissAction?

    func callAsFunction(_ id: UUID) {
        leave?()
        AppRouter.shared.open(.record(id))
    }
}

extension DeviceAdmin {
    /// The list as the server last gave it, or as a sample launch wants it seen.
    var agentList: DeviceListResponse? {
        #if DEBUG
        if let list, let sample = SampleAgents.list(list) { return sample }
        #endif
        return list
    }
    /// Whether the server can be asked to make agents, and change what they may do.
    var makesAgents: Bool { agentList?.agentFeatures != nil }

    /// Keeps the list fresh while a page of Settings › Agents shows it, without starting from nothing on each.
    func keepFresh(_ app: AppModel) async {
        guard app.hasDevices else { return }
        while !Task.isCancelled, let wait = await reload(app) {
            try? await Task.sleep(for: max(wait, .seconds(isAdding ? 2 : 5)))
        }
    }
}

private struct AgentChoice: Hashable { var kind: AgentKind, name: String? }

/// Settings › Agents: those that can reach the server, those that could, and what goes for all of them.
struct AgentsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
    @State private var admin = DeviceAdmin()
    /// Why the last choice on an agent's page didn't get through, when I'd already left it.
    @State private var unsaved: String?
    @State private var shown: AgentChoice?

    var body: some View {
        Form {
            if let problem { Section { Text(problem).foregroundStyle(admin.error == nil || isLimited ? Palette.muted : Palette.due) } }
            if let unsaved { Section { Text(unsaved).foregroundStyle(Palette.due) } }
            if let list = admin.agentList, !isLimited {
                made(sorted(list.agents))
                if admin.makesAgents {
                    unmade(list.agents)
                    if list.hasSwitch { CloudAgentsSection(list: list, admin: admin) }
                }
            } else if admin.error == nil, !isLimited {
                HStack(spacing: 10) { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
            }
            if let library = app.library, library.isWhole {
                Section {
                    NavigationLink { HouseRulesView(library: library) } label: {
                        LabeledContent("House Rules", value: library.agentRules.allSatisfy(\.isWhitespace) ? "None" : "")
                    }
                } footer: {
                    Text("What you want every agent to know, such as “no meetings on Fridays”. Each reads it when it starts.")
                }
                AgentTimeZoneSection(library: library)
            }
        }
        .navigationTitle("Agents").navigationBarTitleDisplayMode(.inline)
        .task(id: phase == .active ? app.connection?.token : nil) { if phase == .active { await admin.keepFresh(app) } }
        .refreshable { await admin.reload(app) }
        .onChange(of: admin.list) { _, list in if let list { AgentRoster.shared.learn(list) } }
        // Not by links: one would take its page away when its row goes, as it does once a key is made.
        .navigationDestination(item: $shown) { AgentPage(kind: $0.kind, name: $0.name, admin: admin, unsaved: $unsaved) }
    }

    @ViewBuilder private func made(_ agents: [AgentInfo]) -> some View {
        if !agents.isEmpty {
            Section {
                ForEach(agents) { a in
                    let standing = AgentStanding(a)
                    Button { shown = AgentChoice(kind: a.setupKind, name: a.name) } label: { AgentRow(title: a.title, detail: standing.text, isConnected: standing.isConnected) }.buttonStyle(.plain)
                }
            }
        }
    }

    private func unmade(_ agents: [AgentInfo]) -> some View {
        let made = agents.map(\.setupKind), kinds: [AgentKind] = AgentKind.allCases.filter { $0 == .other || !made.contains($0) }
        return Section("Add an Agent") {
            ForEach(kinds) { kind in
                Button { shown = AgentChoice(kind: kind, name: nil) } label: { AgentRow(title: kind.title, detail: kind.whereItRuns, isOther: kind == .other) }.buttonStyle(.plain)
            }
        }
    }

    private var isLimited: Bool { app.library?.isWhole == false }

    private var problem: String? {
        if isLimited { return "Only a device with your whole library can set up agents. Use one of those." }
        if let error = admin.error { return error }
        guard admin.agentList != nil, !admin.makesAgents else { return nil }
        return "Your server needs an update before agents can be set up here. Until then you can pause those you have, set their limits or revoke them."
    }

    private func sorted(_ agents: [AgentInfo]) -> [AgentInfo] {
        let order = AgentKind.allCases
        return agents.sorted { a, b in
            let (x, y) = (order.firstIndex(of: a.setupKind)!, order.firstIndex(of: b.setupKind)!)
            return x != y ? x < y : a.name < b.name
        }
    }
}

extension Library {
    /// Whether this device has everything, which managing agents takes.
    var isWhole: Bool {
        _ = snapshot
        #if DEBUG
        if SampleAgents.mode == .limited { return false }
        #endif
        return (try? store.scope())?.everything ?? true
    }
}

extension AgentStanding {
    var isConnected: Bool { if case .connected = self { true } else { false } }
}

private struct AgentRow: View {
    let title: String
    let detail: String
    var isConnected = false
    /// Not one agent but any.
    var isOther = false
    @ScaledMetric private var size: CGFloat = 34
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(spacing: 14) {
            // The largest text needs the width.
            if textSize.isAccessibilitySize {} else if isOther {
                Circle().fill(Palette.pill).frame(width: size, height: size).overlay { Glyph("plus", size: 18).foregroundStyle(Palette.muted) }
            } else { AgentAvatar(name: title, size: size).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Palette.ink)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if isConnected { Circle().fill(Palette.syncGreen).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 } }
                    Text(detail).font(.subheadline).foregroundStyle(Palette.muted)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// House rules that couldn't be saved, for the next time they're opened.
enum HouseRulesDraft {
    private static let key = "houseRulesDraft"
    static var kept: String? {
        get { UserDefaults.standard.string(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// One note for every agent, saved as it's typed.
struct HouseRulesView: View {
    let library: Library
    @Environment(\.scenePhase) private var phase
    @State private var text = ""
    /// As last read or saved, to tell what I typed from a change made elsewhere.
    @State private var saved: String?
    @State private var failed = false
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $text)
            .focused($focused)
            .scrollContentBackground(.hidden)
            .contentMargins(.horizontal, 16, for: .scrollContent).contentMargins(.vertical, 12, for: .scrollContent)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("No meetings on Fridays.\nKeep to-do titles short.\nAsk before spending money.").foregroundStyle(.placeholder)
                        .padding(.horizontal, 21).padding(.vertical, 20).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
            .background(Palette.pane.ignoresSafeArea())
            .accessibilityLabel("House Rules")
            .safeAreaInset(edge: .bottom) {
                if !focused {
                    Text("Every agent reads this, including those in the cloud.").font(.footnote).foregroundStyle(Palette.muted)
                        .multilineTextAlignment(.center).padding(12)
                }
            }
            .navigationTitle("House Rules").navigationBarTitleDisplayMode(.inline)
            .toolbar { if focused { ToolbarItem(placement: .confirmationAction) { Button("Done") { focused = false; save() } } } }
            .onChange(of: library.agentRules, initial: true) { _, new in
                if saved == nil { text = HouseRulesDraft.kept ?? new } else if text == saved { text = new }
                saved = new
            }
            .onAppear { if library.agentRules.isEmpty { focused = true } }
            .task(id: text) {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { save() }
            }
            .onChange(of: phase) { if phase != .active { save() } }
            .onDisappear(perform: save)
            .alert("The house rules couldn’t be saved", isPresented: $failed) {}
    }

    private func save() {
        guard let saved, text != saved else { return }
        if library.setAgentRules(text) { (self.saved, HouseRulesDraft.kept) = (text, nil) } else { (HouseRulesDraft.kept, failed) = (text, true) }
    }
}
