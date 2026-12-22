import BureauKit
import SwiftUI

/// Add to Bureau, in the share sheet: the to-do as it will be, with its list, When and tags along the bottom.
struct ShareForm: View {
    /// What the form offers, read once when it opens.
    struct Choices: Equatable {
        var snapshot = LibrarySnapshot()
        var tags: [String] = []
    }

    let item: SharedItem
    /// nil when Bureau isn't connected.
    let choices: Choices?
    let save: (NewTodo) async throws -> Void
    let close: () -> Void

    @State private var title = ""
    @State private var notes = ""
    @State private var list = ListID.inbox
    @State private var when: WhenChoice?
    @State private var tags: [String] = []
    @State private var picksDate = false
    @State private var saving = false
    @State private var failure: String?
    @FocusState private var focus: Field?

    private enum Field { case title, notes }

    var body: some View {
        NavigationStack {
            Group {
                if let choices { form(choices) } else {
                    ContentUnavailableView("Bureau isn’t connected", systemImage: "star",
                                           description: Text("Open Bureau and connect it to your server. Then you can add to-dos from here."))
                }
            }
            .navigationTitle("Add to Bureau")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark", role: .cancel, action: close) }
                if choices != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add", systemImage: "checkmark", action: add).disabled(isEmpty || saving).keyboardShortcut(.return)
                    }
                }
            }
        }
        .onAppear { (title, notes) = (item.title, item.notes) }
        .alert("Couldn’t add the to-do", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
        } message: { Text(failure ?? "") }
        .sheet(isPresented: $picksDate) { DatePick(when: $when) }
    }

    private var isEmpty: Bool { title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func form(_ choices: Choices) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(Palette.checkFill)
                        .strokeBorder(Palette.checkBorder, lineWidth: 1.5)
                        .frame(width: 23, height: 23)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 5 }
                        .accessibilityHidden(true)
                    TextField("New To-Do", text: $title, axis: .vertical).fontWeight(.semibold).focused($focus, equals: .title)
                        .lineLimit(1...5)
                        .onChange(of: title) { _, new in
                            // Return moves on rather than starting a second line.
                            guard new.contains("\n") else { return }
                            title = new.replacing("\n", with: "")
                            focus = .notes
                        }
                }
                TextField("Notes", text: $notes, axis: .vertical).lineLimit(2...10).foregroundStyle(Palette.muted)
                    .focused($focus, equals: .notes)
                    .padding(.leading, 37)
                chips(choices)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.card).shadow(color: .black.opacity(0.12), radius: 12, y: 4))
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.pane)
    }

    // MARK: List, When, tags

    private func chips(_ choices: Choices) -> some View {
        ChipFlow(spacing: 8) {
            Menu { listMenu(choices.snapshot) } label: {
                chip(list.title(in: choices.snapshot), list.symbol, tint: list.tint)
            }
            .accessibilityLabel("List, \(list.title(in: choices.snapshot))")
            Menu { whenMenu } label: { chip(whenTitle, whenSymbol, tint: whenTint) }
                .accessibilityLabel("When, \(when == nil ? "not set" : whenTitle)")
            if !choices.tags.isEmpty {
                Menu {
                    ForEach(choices.tags, id: \.self) { tag in
                        Toggle(tag, isOn: Binding(get: { tags.contains(tag) }, set: { on in
                            if on { tags.append(tag) } else { tags.removeAll { $0 == tag } }
                        }))
                    }
                } label: { chip(tags.isEmpty ? "Tags" : tags.joined(separator: ", "), "tag", tint: Palette.metaIcon) }
                .menuActionDismissBehavior(.disabled)
            }
        }
        .padding(.leading, 37)
    }

    private func chip(_ title: String, _ symbol: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(tint).imageScale(.small)
            Text(title).foregroundStyle(Palette.ink).lineLimit(1)
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .frame(minHeight: 34)
        .background(Capsule().fill(Palette.pill))
        .contentShape(Capsule())
    }

    @ViewBuilder private func listMenu(_ s: LibrarySnapshot) -> some View {
        let open = s.projects.filter(\.isOpen)
        Picker("List", selection: $list) {
            Label("Inbox", systemImage: "tray").tag(ListID.inbox)
            // Laid out as the lists are: projects in no area, then each area with its own.
            ForEach(open.filter { s.area($0.area) == nil }) { Label($0.title, systemImage: "circle").tag(ListID.project($0.id)) }
        }
        ForEach(s.areas) { area in
            Section {
                Picker(area.title, selection: $list) {
                    Label(area.title, systemImage: areaSymbol(area.title)).tag(ListID.area(area.id))
                    ForEach(open.filter { $0.area == area.id }) { Label($0.title, systemImage: "circle").tag(ListID.project($0.id)) }
                }
            }
        }
    }

    @ViewBuilder private var whenMenu: some View {
        let today = Day.today()
        Button("Today", systemImage: "star") { when = .day(today) }
        Button("This Evening", systemImage: "moon") { when = .day(today, evening: true) }
        Button("Tomorrow", systemImage: "sunrise") { when = .day(today.adding(days: 1)) }
        Button("Choose a Date…", systemImage: "calendar") { picksDate = true }
        Divider()
        Button("Anytime", systemImage: "menubar.rectangle") { when = .anytime }
        Button("Someday", systemImage: "archivebox") { when = .someday }
        if when != nil {
            Divider()
            Button("Clear", systemImage: "xmark", role: .destructive) { when = nil }
        }
    }

    private var whenTitle: String {
        switch when {
        case nil: "When"
        case .anytime: "Anytime"
        case .someday: "Someday"
        case .day(let d, let evening): DayText.when(d, evening: evening, today: .today(), calendar: .current)
        }
    }

    private var whenSymbol: String {
        switch when {
        case .anytime: "menubar.rectangle"
        case .someday: "archivebox"
        case .day(_, evening: true): "moon.fill"
        case .day(let d, _) where d == .today(): "star.fill"
        default: "calendar"
        }
    }

    private var whenTint: Color {
        switch when {
        case nil: Palette.metaIcon
        case .anytime: Palette.anytime
        case .someday: Palette.someday
        case .day(_, evening: true): Palette.evening
        case .day(let d, _): d == .today() ? Palette.star : Palette.upcoming
        }
    }

    private func add() {
        saving = true
        let todo = NewTodo(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                           notes: notes.trimmingCharacters(in: .whitespacesAndNewlines), list: list, when: when, tags: tags)
        Task {
            do { try await save(todo) } catch {
                failure = (error as? ReplicaFailure).map { String(localized: $0.localizedStringResource) } ?? "Bureau couldn’t save it."
            }
            saving = false
        }
    }
}

/// A calendar to choose a day from today on.
private struct DatePick: View {
    @Binding var when: WhenChoice?
    @State private var date = Date.now
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DatePicker("When", selection: $date, in: Date.now..., displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding(.horizontal)
                .frame(maxHeight: .infinity, alignment: .top)
                .navigationTitle("When").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", systemImage: "checkmark") {
                            when = .day(Day(date))
                            dismiss()
                        }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .onAppear { if case .day(let d, _)? = when { date = max(d.date(), .now) } }
    }
}

/// Chips in rows, wrapping where they run out of room.
private struct ChipFlow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, place(subviews, width: bounds.width).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width { (x, y, row) = (0, y + row + spacing, 0) }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return (frames, CGSize(width: widest, height: y + row))
    }
}
