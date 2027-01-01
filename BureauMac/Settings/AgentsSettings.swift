import BureauClient
import BureauCore
import BureauKit
import SwiftUI

/// Settings › Agents: each agent's setup page, and what goes for all of them. Only a device with the whole library may
/// set them up; the server enforces that, and this says so when it refuses.
struct AgentsSettings: View {
    /// nil: whichever is first.
    enum Page: Hashable { case agent(String?), everyone }

    struct Entry: Identifiable, Equatable {
        var name: String, place: AgentPlace, info: AgentInfo?
        var id: String { name }
        var title: String { AgentStyle.name(name) }
    }

    static let width: CGFloat = 780, height: CGFloat = 620

    @Environment(AppModel.self) private var model
    @State private var admin = DeviceAdmin()
    @State private var page = Page.agent(nil)
    @State private var isNaming = false

    var body: some View {
        Group {
            if !model.hasDevices {
                ContentUnavailableView("Not Connected", systemImage: "sparkles", description: Text("Connect this Mac to your server in the Sync tab first."))
            } else if let list = admin.list, let library = model.library {
                let entries = Self.entries(list.agents, drafts: AgentDrafts.shared)
                HStack(spacing: 0) {
                    sidebar(entries)
                    Divider()
                    detail(entries, library).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if let error = admin.error {
                ContentUnavailableView("Agents Can’t Be Set Up Here", systemImage: "sparkles", description: Text(error))
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Before there's a list, and so before a page takes in what was kept.
        .onChange(of: model.connection?.serverURL, initial: true) { _, url in if let url { AgentDrafts.shared.use(server: url.absoluteString) } }
        .task(id: model.connection?.token) { await admin.watch(model) }
        .onChange(of: admin.list?.agents, initial: true) { _, agents in
            guard let agents else { return }
            // Or one revoked again would come back as not set up.
            if let c = model.connection { AgentRoster.shared.use(server: c.serverURL.absoluteString, device: c.deviceName) }
            AgentDrafts.shared.drop(agents.map(\.name))
            AgentRoster.shared.take(agents)
        }
        // It gets through soon after its key is pasted.
        .onChange(of: isWaiting, initial: true) { admin.isAdding = isWaiting }
        #if DEBUG
        .onAppear { if let p = SampleLaunchOptions.agentPage { page = p } }
        #endif
    }

    private var isWaiting: Bool {
        guard let agents = admin.list?.agents, case .agent(let name?) = shown(Self.entries(agents, drafts: .shared)) else { return false }
        return AgentStanding(agents.first { $0.name == name }) == .waiting
    }

    /// Those the server knows, then those I've named and not connected yet.
    static func entries(_ agents: [AgentInfo], drafts: AgentDrafts) -> [Entry] {
        let known = agents.map { Entry(name: $0.name, place: $0.place, info: $0) }.sorted { $0.name < $1.name }
        return known + drafts.names.compactMap { name in
            agents.contains { $0.name == name } ? nil : drafts[name].map { Entry(name: name, place: $0.place, info: nil) }
        }
    }

    /// The first instead of one that's gone from the list, as when it was revoked.
    private func shown(_ entries: [Entry]) -> Page {
        if case .agent(let name) = page, !entries.contains(where: { $0.name == name }) { .agent(entries.first?.name) } else { page }
    }

    private func sidebar(_ entries: [Entry]) -> some View {
        List(selection: Binding(get: { shown(entries) }, set: { if let new = $0 { page = new } })) {
            Section {
                ForEach(entries) { e in
                    row(e.title, Self.detail(e), e.info.flatMap { AgentAccess($0.permissions, $0.scope).reach }) { AgentTile(name: e.name, size: 28) }.tag(Page.agent(e.name))
                }
            }
            Section {
                row("Every Agent", "House rules, cloud access") {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.pill).frame(width: 28, height: 28)
                        .overlay(Image(systemName: "person.2").font(.system(size: 12)).foregroundStyle(Palette.muted))
                }
                .tag(Page.everyone)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Button { isNaming = true } label: { Label("Add Agent…", systemImage: "plus").padding(.vertical, 2) }
                    .buttonStyle(.borderless)
                    .disabled(!admin.canMakeAgents)
                    .popover(isPresented: $isNaming, arrowEdge: .top) {
                        NameAgent(taken: Set(entries.map(\.name))) { name in
                            isNaming = false
                            AgentDrafts.shared.add(name, .mac)
                            page = .agent(name)
                        }
                    }
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .frame(width: 216)
    }

    private func row(_ title: String, _ detail: String, _ reach: String? = nil, @ViewBuilder _ icon: () -> some View) -> some View {
        HStack(spacing: 9) {
            icon()
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                if let reach { Text(reach).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private static func detail(_ e: Entry) -> String { brief(AgentStanding(e.info)) }

    static func brief(_ standing: AgentStanding) -> String {
        switch standing {
        case .notSetUp: "Not set up"
        case .waiting: "Waiting for its first call"
        case .connected(let last): DeviceAdmin.lastSeen(last, prefix: "Used")
        case .paused: "Paused"
        case .noKey: "Can’t connect"
        }
    }

    @ViewBuilder private func detail(_ entries: [Entry], _ library: Library) -> some View {
        switch shown(entries) {
        case .everyone: EveryAgentPage(library: library, admin: admin)
        case .agent(let name):
            if let entry = entries.first(where: { $0.name == name }) {
                AgentPage(entry: entry, admin: admin, library: library).id(entry.name)
            } else {
                ContentUnavailableView {
                    Label("No Agents", systemImage: "sparkles")
                } description: {
                    Text(admin.canMakeAgents ? "Add one, such as Claude Code, and give it a name. Then choose what it may do." : AgentPage.oldServer)
                } actions: {
                    Button("Add Agent…") { isNaming = true }.disabled(!admin.canMakeAgents)
                }
            }
        }
    }
}

/// An agent's initial in its colour.
struct AgentTile: View {
    let name: String, size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(AgentStyle.color(name)).frame(width: size, height: size)
            .overlay(Text(initials).font(.system(size: size * 0.46, weight: .bold)).foregroundStyle(.white))
            .accessibilityHidden(true)
    }

    private var initials: String { AgentStyle.initial(AgentStyle.name(name)) }
}

/// A new agent's name.
private struct NameAgent: View {
    let taken: Set<String>
    let add: (String) -> Void
    @State private var typed = ""

    var body: some View {
        let name = AgentName.make(typed)
        VStack(alignment: .leading, spacing: 10) {
            Text("What’s it called?").font(.headline)
            TextField("Name", text: $typed, prompt: Text("Claude Code")).textFieldStyle(.roundedBorder).labelsHidden()
                .onSubmit { if isFree(name) { add(name) } }
            Text(taken.contains(name) ? "There’s already one with that name." : "It signs what it adds with this name, which can’t be changed later.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Add") { add(name) }.keyboardShortcut(.defaultAction).disabled(!isFree(name))
            }
        }
        .padding(16)
        .frame(width: 270)
    }

    private func isFree(_ name: String) -> Bool { DeviceName.isValid(name) && !taken.contains(name) }
}

/// What goes for all of them: the house rules, whether those in a cloud get in, and the day their limits go by.
private struct EveryAgentPage: View {
    let library: Library
    let admin: DeviceAdmin

    var body: some View {
        Form {
            Section {
                HouseRules(library: library).disabled(!admin.canMakeAgents)
            } header: {
                Text("House Rules")
            } footer: {
                Text(admin.canMakeAgents ? "What you want every agent to know. Each gets it when it starts, so there’s no need to tell them one by one."
                     : AgentPage.oldServer)
            }
            if admin.canMakeAgents, let list = admin.list, list.hasSwitch { CloudAgentsSection(list: list, admin: admin) }
            AgentTimeZoneSection(library: library)
        }
        .formStyle(.grouped)
    }
}

/// The rules as text, saved when editing ends.
private struct HouseRules: View {
    let library: Library
    @State private var text = ""
    /// As last read or saved, so only what I changed is written.
    @State private var saved = ""
    @State private var failed = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .frame(height: 170)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("No meetings on Fridays.\nAsk before you add anything to Personal.\nKeep notes short.").foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("House rules")
            if failed { Text("These couldn’t be saved. Try again.").font(.callout).foregroundStyle(.red) }
        }
        .onAppear { (text, saved) = (library.agentRules, library.agentRules) }
        .onChange(of: library.agentRules) { _, new in
            // Changed on another device, while I'm not changing it here.
            if text == saved { text = new }
            saved = new
        }
        .onChange(of: focused) { if !focused { save() } }
        // And whenever I stop for a moment, in case the Mac sleeps or Bureau quits badly.
        .task(id: text) {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { save() }
        }
        .onDisappear(perform: save)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in save() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in save() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in save() }
    }

    private func save() {
        guard text != saved else { return }
        failed = !library.setAgentRules(text)
        if !failed { saved = text }
    }
}
