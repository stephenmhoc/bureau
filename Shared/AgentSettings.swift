import BureauClient
import BureauCore
import BureauKit
import SwiftUI

/// An agent's daily limits, from Settings › Agents.
struct AgentLimitsSheet: View {
    let agent: AgentInfo
    let admin: DeviceAdmin
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var limits: AgentLimits
    @State private var isSaving = false
    @State private var error: String?
    private var changes: Bool { AgentPolicy(name: agent.name, permissions: Set(agent.permissions), scope: agent.scope).changesOthers }

    init(agent: AgentInfo, admin: DeviceAdmin) {
        (self.agent, self.admin) = (agent, admin)
        _limits = State(initialValue: agent.limits ?? .standard)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    row("To-dos", $limits.suggestions, .suggestions)
                    row("Needs you", $limits.needsYou, .needsYou)
                    if agent.limitsNotes { row("Notes", $limits.notes, .notes) }
                    if changes { row("Changes", $limits.changes, .changes) }
                } footer: {
                    Text("How many to-dos \(AgentStyle.name(agent.name)) may add, and how many it may say need you, in a day. "
                         + "A new project or heading counts as one. " + (agent.limitsNotes ? "Notes counts new notes and journal entries together, not edits. " : "") + (changes ? "Changes counts what it does to what isn’t its own, but for edits to the text of notes. " : "") + "With 0 it can’t at all.")
                }
                if let error { Text(error).foregroundStyle(Palette.due) }
            }
            .formStyle(.grouped)
            .navigationTitle("Daily Limits")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(isSaving) }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving { ProgressView().controlSize(.small) } else { Button("Save", action: save).disabled(limits == agent.limits) }
                }
            }
        }
        #if os(macOS)
        .frame(width: 440, height: (agent.limitsNotes ? 335 : 270) + (changes ? 90 : 0))
        #else
        .presentationDetents([.medium, .large])
        #endif
        .interactiveDismissDisabled(isSaving)
    }

    private func row(_ title: String, _ value: Binding<Int>, _ kind: AgentLimits.Kind) -> some View {
        LabeledContent {
            HStack(spacing: 10) {
                LimitField(title: title, value: value)
                Stepper(title, value: value, in: 0...1000).labelsHidden()
            }
        } label: {
            Text(title)
            if let today = Self.used(agent, kind) { Text(today).font(PublishForm.detail).foregroundStyle(Palette.muted) }
        }
    }

    /// "7 today, 2 refused"
    static func used(_ agent: AgentInfo, _ kind: AgentLimits.Kind) -> String? {
        guard let today = agent.today else { return nil }
        let refused = switch kind {
        case .suggestions: today.blockedSuggestions
        case .needsYou: today.blockedNeedsYou
        case .notes: today.blockedNotes
        case .changes: today.blockedChanges
        }
        return "\(today[kind]) today" + (refused > 0 ? ", \(refused) refused" : "")
    }

    private func save() {
        (isSaving, error) = (true, nil)
        Task {
            do { try await admin.setLimits(limits, of: agent, app); dismiss() } catch { self.error = DeviceAdmin.describe(error) }
            isSaving = false
        }
    }
}

/// A number typed digit by digit, so Save has what's there without the field being left first.
private struct LimitField: View {
    let title: String
    @Binding var value: Int
    @State private var text = ""
    /// The last number there was, which is what it still is when the field is emptied.
    @State private var before = 0
    @ScaledMetric private var width = 52
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text).labelsHidden().focused($focused)
            .multilineTextAlignment(.trailing).monospacedDigit().frame(width: width)
            #if os(iOS)
            .keyboardType(.numberPad)
            #endif
            .onAppear { (text, before) = (String(value), value) }
            .onChange(of: text) {
                let typed = String(text.filter { "0"..."9" ~= $0 }.prefix(4)), digits = Int(typed).map { String(min(1000, $0)) } ?? ""
                value = Int(digits) ?? before
                if digits != text { text = digits }
            }
            .onChange(of: value) { before = value; if Int(text) != value, !(focused && text.isEmpty) { text = String(value) } }
            .onChange(of: focused) { if !focused { text = String(value) } }
    }
}

extension DeviceListResponse {
    /// Not on a server from before it (0.5.0) whose address is on: it has nothing here to turn that off.
    var hasSwitch: Bool { agentWeb != nil || agentAddress == nil }
}

/// Whether agents in someone's cloud get in at all, in Settings › Agents and on the page of one that needs it.
struct CloudAgentsSection: View {
    /// What the server said last.
    let list: DeviceListResponse
    let admin: DeviceAdmin
    /// Said first, on an agent's own page.
    var about: String?
    @Environment(AppModel.self) private var app
    /// What it's being changed to, until the server has.
    @State private var wanted: Bool?
    @State private var error: String?

    var body: some View {
        Section {
            if let about { Text(about).fixedSize(horizontal: false, vertical: true) }
            if let isOn = list.agentWeb {
                Toggle("Allow Cloud Agents", isOn: Binding { wanted ?? isOn } set: { set($0) }).disabled(wanted != nil)
            } else {
                LabeledContent("Allow Cloud Agents", value: "Not set up")
            }
            if let error { Text(error).foregroundStyle(Palette.due) }
        } header: {
            Text("Cloud Agents")
        } footer: {
            Text(list.agentWeb == nil
                 ? "Your server needs a web address for them first, which is set up once. On your Mac, in Bureau’s folder, run scripts/deploy.sh agents-web setup. Then you turn it on and off here."
                 : "Agents that run in the cloud, such as Claude Duet and Muse, reach your server at a web address. Anyone can find it, but only an agent with a key or a sign-in code you made gets in. While this is off, nobody gets in that way.")
        }
    }

    private func set(_ on: Bool) {
        (wanted, error) = (on, nil)
        Task {
            do { try await admin.setWeb(on, app) } catch { self.error = "That wasn’t changed. " + DeviceAdmin.describe(error) }
            wanted = nil
        }
    }
}

/// Makes a code for signing an app in, and shows it while it works: it goes into a page, maybe on another device.
struct SignInCodeButton: View {
    /// Whether making one is possible just now.
    var isEnabled = true
    let make: () async throws -> InviteResponse
    @State private var code: InviteResponse?
    @State private var isMaking = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Gone when it no longer works.
            TimelineView(.explicit([.distantPast, code?.expiresAt ?? .distantPast])) { context in
                if let code, context.date < code.expiresAt {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 12) {
                            Text(verbatim: SetupCode.display(code.code)).font(.title2.monospaced().weight(.semibold)).foregroundStyle(Palette.ink)
                                .textSelection(.enabled).minimumScaleFactor(0.6).lineLimit(1)
                                .accessibilityLabel(code.code.map(String.init).joined(separator: " "))
                            CopyButton(title: "Copy", text: SetupCode.display(code.code), expires: code.expiresAt).id(code.code)
                                .buttonStyle(.bordered).fixedSize().accessibilityIdentifier("Copy Code")
                        }
                        Text("Works once, until \(code.expiresAt.formatted(date: .omitted, time: .shortened)). Paste or type it only on the page your app opened.")
                            .foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            HStack(spacing: 10) {
                Button(code == nil ? "Make a Sign-In Code" : "Make Another Code", action: start).disabled(isMaking || !isEnabled)
                if isMaking { ProgressView().controlSize(.small) }
            }
            if let error { Text(error).foregroundStyle(Palette.due) }
        }
    }

    private func start() {
        (isMaking, error) = (true, nil)
        Task {
            do { code = try await make() } catch { self.error = DeviceAdmin.describe(error) }
            isMaking = false
        }
    }
}

/// What an agent may do: for each kind of item, what with whose. Every permission there is has its own switch.
struct PermissionSections: View {
    let access: AgentAccess
    let change: ((inout AgentAccess) -> Void) -> Void

    var body: some View {
        ForEach(Permission.Kind.allCases, id: \.self) { kind in
            Section {
                PermissionGrid(kind: kind, access: access, change: change)
            } footer: {
                if kind == .todos { Text("Its own are those it made and those you gave it. One it made is yours once you’ve changed it.") }
            }
        }
        Section {
            Toggle(isOn: Binding { access.may(.ask) } set: { on in change { $0.set(.ask, on) } }) {
                Text("Notify you")
                Text("With a question, or a to-do that needs you.")
            }
        }
    }
}

/// Actions down, owners across.
private struct PermissionGrid: View {
    let kind: Permission.Kind
    let access: AgentAccess
    let change: ((inout AgentAccess) -> Void) -> Void
    @Environment(\.dynamicTypeSize) private var textSize

    private var actions: [Permission.Action] { Permission.Action.allCases.filter { Permission($0, kind) != nil } }

    var body: some View {
        if textSize >= .xxLarge {
            // Three columns of it don't fit.
            ForEach(actions.flatMap { action in Permission.Owner.allCases.compactMap { Permission(action, kind, $0) } }, id: \.self) { Toggle($0.title, isOn: isOn($0)) }
        } else {
            Grid(horizontalSpacing: 0, verticalSpacing: Self.spacing) {
                GridRow {
                    Text(kind.title).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(Permission.Owner.allCases, id: \.self) { Text($0.title).font(PublishForm.detail).foregroundStyle(Palette.muted).frame(width: Self.column) }
                }
                .accessibilityHidden(true)
                ForEach(actions, id: \.self) { action in
                    GridRow {
                        Text(action.title).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
                        ForEach(Permission.Owner.allCases, id: \.self) { owner in
                            if let permission = Permission(action, kind, owner) { PermissionBox(title: permission.title, isOn: isOn(permission)).frame(width: Self.column) } else { Color.clear.frame(width: Self.column, height: 1) }
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func isOn(_ permission: Permission) -> Binding<Bool> {
        Binding { access.may(permission) } set: { on in change { $0.set(permission, on) } }
    }

    #if os(macOS)
    private static let spacing: CGFloat = 7, column: CGFloat = 76
    #else
    private static let spacing: CGFloat = 0, column: CGFloat = 68
    #endif
}

private struct PermissionBox: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        #if os(macOS)
        Toggle(title, isOn: $isOn).toggleStyle(.checkbox).labelsHidden().help(title)
        #else
        Button { isOn.toggle() } label: {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle").font(.title3)
                .foregroundStyle(isOn ? AnyShapeStyle(Palette.syncGreen) : AnyShapeStyle(Palette.checkBorder))
                .contentTransition(.symbolEffect(.replace))
                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .sensoryFeedback(.selection, trigger: isOn)
        .accessibilityRepresentation { Toggle(title, isOn: $isOn) }
        #endif
    }
}

/// The apps signed in as an agent, each of which can be signed out by itself.
struct SignInsSection: View {
    let agent: AgentInfo
    let admin: DeviceAdmin
    @Environment(AppModel.self) private var app
    @State private var leaving: AgentSignIn?

    var body: some View {
        if !agent.signIns.isEmpty {
            Section {
                ForEach(agent.signIns) { s in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.app).foregroundStyle(Palette.ink)
                            Text(Self.detail(s)).font(PublishForm.detail).foregroundStyle(Palette.muted)
                        }
                        .accessibilityElement(children: .combine)
                        Spacer(minLength: 8)
                        Button("Sign Out…", role: .destructive) { leaving = s }.buttonStyle(.borderless).accessibilityLabel("Sign out \(s.app)")
                    }
                }
                // On the rows: on the section, its header and footer would each present it too.
                .confirmationDialog("Sign \(leaving?.app ?? "it") out?", isPresented: Binding { leaving != nil } set: { if !$0 { leaving = nil } }, titleVisibility: .visible, presenting: leaving) { s in
                    Button("Sign Out", role: .destructive) { admin.signOut(s, of: agent, app) }
                } message: { _ in Text("It can’t read or change anything until you sign it in again. What it did stays.") }
            } header: { Text("Signed In") } footer: { Text("These apps act as \(AgentStyle.name(agent.name)), and may do what it may.") }
        }
    }

    static func detail(_ s: AgentSignIn) -> String {
        "\(s.host), signed in \(s.createdAt.formatted(date: .abbreviated, time: .omitted)). " + (s.lastUsed == nil ? "Not used yet." : DeviceAdmin.lastSeen(s.lastUsed, prefix: "Used") + ".")
    }
}

/// The time zone agents' days go by, in Settings › Agents. It syncs: the server and every device use the same one.
struct AgentTimeZoneSection: View {
    let library: Library
    @State private var isChoosing = false
    @State private var failed = false
    /// Shown once the sheet has gone, or the alert wouldn't come up.
    @State private var willFail = false

    var body: some View {
        let zone = library.chosenTimeZone
        Section {
            Button { isChoosing = true } label: {
                LabeledContent("Time zone") {
                    HStack(spacing: 6) {
                        Text(zone.map(ZoneName.city) ?? "Not set")
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // On the row: on the section, its header and footer would each present it too.
            .sheet(isPresented: $isChoosing, onDismiss: { (failed, willFail) = (willFail, false) }) {
                TimeZoneSheet(chosen: zone) { new in
                    willFail = !library.setHomeTimeZone(new)
                    isChoosing = false
                }
            }
            .alert("The time zone couldn’t be changed", isPresented: $failed) {}
        } header: {
            Text("Agents’ Days")
        } footer: {
            Text((zone == nil ? "Until you choose one, your server goes by its own. " : "")
                 + "Daily limits start over at midnight there, and Nightly’s entry is due at \(Nightly.dueHour)am.")
        }
    }
}

private struct TimeZoneSheet: View {
    let chosen: TimeZone?
    let choose: (TimeZone) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let found = ZoneName.matching(query)
        NavigationStack {
            List {
                if query.isEmpty { Section("On \(thisDevice)") { row(.current) } }
                Section { ForEach(found, id: \.identifier) { row($0) } }
            }
            .overlay { if found.isEmpty { ContentUnavailableView.search(text: query) } }
            .navigationTitle("Time Zone")
            #if os(macOS)
            .searchable(text: $query, placement: .toolbar, prompt: "City")
            #else
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "City")
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 440, height: 460)
        #endif
    }

    private func row(_ zone: TimeZone) -> some View {
        Button { choose(zone) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(ZoneName.city(zone)).foregroundStyle(Palette.ink)
                    Text(ZoneName.detail(zone)).font(PublishForm.detail).foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 8)
                if zone.identifier == chosen?.identifier { Image(systemName: "checkmark").foregroundStyle(Palette.textButton).accessibilityLabel("Chosen") }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

enum ZoneName {
    /// "America/Argentina/Buenos_Aires" → "Buenos Aires"
    static func city(_ zone: TimeZone) -> String {
        (zone.identifier.split(separator: "/").last.map(String.init) ?? zone.identifier).replacingOccurrences(of: "_", with: " ")
    }

    /// "Central Time, America"
    static func detail(_ zone: TimeZone) -> String {
        let parts = zone.identifier.split(separator: "/")
        return ([zone.localizedName(for: .generic, locale: .current)] + [parts.count > 1 ? String(parts[0]) : nil]).compactMap(\.self).joined(separator: ", ")
    }

    /// With the words each is found by, which are slow to make.
    private static let all = TimeZone.knownTimeZoneIdentifiers.compactMap(TimeZone.init(identifier:)).map { (zone: $0, city: city($0), detail: detail($0)) }.sorted { $0.city < $1.city }

    static func matching(_ query: String) -> [TimeZone] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return all.filter { q.isEmpty || $0.city.localizedStandardContains(q) || $0.detail.localizedStandardContains(q) }.map(\.zone)
    }
}
