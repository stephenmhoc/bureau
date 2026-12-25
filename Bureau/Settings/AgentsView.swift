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
            if let list { AgentRoster.shared.learn(list) }
            try? await Task.sleep(for: max(wait, .seconds(isAdding ? 2 : 5)))
        }
    }
}

/// Settings › Agents: those that can reach the server, those that could, and what goes for all of them.
struct AgentsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
    @State private var admin = DeviceAdmin()

    var body: some View {
        Form {
            if let problem { Section { Text(problem).foregroundStyle(admin.error == nil || isLimited ? Palette.muted : Palette.due) } }
            if let list = admin.agentList, !isLimited {
                if !list.agents.isEmpty {
                    Section {
                        ForEach(sorted(list.agents)) { a in
                            NavigationLink { AgentPage(kind: a.setupKind, name: a.name, admin: admin) } label: {
                                AgentRow(title: a.title, detail: AgentStanding(a).text, isConnected: AgentStanding(a).isConnected)
                            }
                        }
                    }
                }
                let new = AgentKind.allCases.filter { kind in kind == .other || !list.agents.contains { $0.setupKind == kind } }
                if admin.makesAgents {
                    Section("Add an Agent") {
                        ForEach(new) { kind in
                            NavigationLink { AgentPage(kind: kind, name: nil, admin: admin) } label: { AgentRow(title: kind.title, detail: kind.whereItRuns, isOther: kind == .other) }
                        }
                    }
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

    var body: some View {
        HStack(spacing: 14) {
            if isOther {
                Circle().fill(Palette.pill).frame(width: size, height: size).overlay { Glyph("plus", size: 18).foregroundStyle(Palette.muted) }
            } else { AgentAvatar(name: title, size: size).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Palette.ink)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if isConnected { Circle().fill(Palette.syncGreen).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 } }
                    Text(detail).font(.subheadline).foregroundStyle(Palette.muted)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// One note for every agent, saved on leaving it.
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
                Text("Every agent reads this, including those in the cloud.").font(.footnote).foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.center).padding(12).opacity(focused ? 0 : 1)
            }
            .navigationTitle("House Rules").navigationBarTitleDisplayMode(.inline)
            .toolbar { if focused { ToolbarItem(placement: .confirmationAction) { Button("Done") { focused = false; save() } } } }
            .onChange(of: library.agentRules, initial: true) { _, new in
                if saved == nil || text == saved { text = new }
                saved = new
            }
            .onAppear { if text.isEmpty { focused = true } }
            .onChange(of: phase) { if phase != .active { save() } }
            .onDisappear(perform: save)
            .alert("The house rules couldn’t be saved", isPresented: $failed) {}
    }

    private func save() {
        guard let saved, text != saved else { return }
        if library.setAgentRules(text) { self.saved = text } else { failed = true }
    }
}
