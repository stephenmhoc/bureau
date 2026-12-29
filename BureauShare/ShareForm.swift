import BureauKit
import SwiftUI

/// Add to Bureau, in the share sheet: the to-do or the note as it will be, with where it goes along the bottom.
struct ShareForm: View {
    /// What the form offers, read once when it opens.
    struct Choices: Equatable {
        var snapshot = LibrarySnapshot()
        var tags: [String] = []
        /// Not on a device limited to some lists.
        var hasInbox = true
        /// Where it goes unless I say otherwise: as `Library.unfiledHome`.
        var home: ListID {
            guard !hasInbox else { return .inbox }
            return snapshot.areas.first.map { .area($0.id) } ?? snapshot.projects.first(where: \.isOpen).map { .project($0.id) } ?? .inbox
        }
    }

    enum New { case todo(NewTodo), note(NewNote) }

    let item: SharedItem
    let capture: NoteCapture
    var files: [SharedFile] = []
    /// How many files couldn't be read, such as a folder.
    var missed = 0
    /// nil when Bureau isn't connected.
    let choices: Choices?
    /// Remembers what was made last.
    var defaults = UserDefaults.standard
    /// Notes to add it to: the latest, or those with these words.
    let notes: (String) async -> [NoteSummary]
    let save: (New) async throws -> Void
    let close: () -> Void
    @State var picksNote = false

    @State private var isNote = false
    @State private var note = NewNote(capture: NoteCapture())
    /// The note it's added to.
    @State private var target: NoteSummary?

    @State private var title = ""
    @State private var details = ""
    @State private var list = ListID.inbox
    @State private var when: WhenChoice?
    @State private var tags: [String] = []
    @State private var picksDate = false
    @State private var saving = false
    @State private var failure: String?
    @FocusState private var focus: Field?

    private enum Field { case title, notes }
    private static let lastWasNote = "ShareMakesNote"
    /// A to-do holds words and links.
    private var isOnlyFiles: Bool { !(files.isEmpty && missed == 0) && capture.isEmpty }

    var body: some View {
        NavigationStack {
            Group {
                if let choices { form(choices) } else {
                    ContentUnavailableView("Bureau isn’t connected", systemImage: "star",
                                           description: Text("Open Bureau and connect it to your server. Then you can add to-dos and notes from here."))
                }
            }
            .navigationTitle("Add to Bureau")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark", role: .cancel, action: close).disabled(saving) }
                if choices != nil, !isOnlyFiles {
                    ToolbarItem(placement: .principal) {
                        Picker("Add as", selection: $isNote) {
                            Text("To-Do").tag(false)
                            Text("Note").tag(true)
                        }
                        .pickerStyle(.segmented).fixedSize()
                    }
                }
                if choices != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add", systemImage: "checkmark", action: add).disabled(isEmpty || saving).keyboardShortcut(.return)
                    }
                }
            }
        }
        .onAppear {
            (title, details) = (item.title, item.notes)
            list = choices?.home ?? .inbox
            note = NewNote(capture: capture, files: files)
            isNote = !files.isEmpty || isOnlyFiles || defaults.bool(forKey: Self.lastWasNote)
        }
        // A to-do goes where the folder is.
        .onChange(of: isNote) {
            guard !isNote, case .folder(let id) = list, let s = choices?.snapshot else { return }
            let place = NotePlace(folder: id)
            list = (s.project(of: place).map { .project($0) } ?? s.area(of: place).map { .area($0) }) ?? choices?.home ?? .inbox
        }
        .alert(isNote ? "Couldn’t save the note" : "Couldn’t add the to-do", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
        } message: { Text(failure ?? "") }
        .sheet(isPresented: $picksDate) { DatePick(when: $when) }
        .sheet(isPresented: $picksNote) { NotePick(target: target, snapshot: choices?.snapshot ?? LibrarySnapshot(), notes: notes, pick: choose) }
    }

    private var isEmpty: Bool { isNote ? note.isEmpty : title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func form(_ choices: Choices) -> some View {
        ScrollView {
            Group { if isNote { noteCard(choices) } else { todoCard(choices) } }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.card).shadow(color: .black.opacity(0.12), radius: 12, y: 4))
                .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.pane)
        .disabled(saving)
    }

    private func todoCard(_ choices: Choices) -> some View {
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
            TextField("Notes", text: $details, axis: .vertical).lineLimit(2...10).foregroundStyle(Palette.muted)
                .focused($focus, equals: .notes)
                .padding(.leading, 37)
            chips(choices)
        }
    }

    // MARK: A note

    private func noteCard(_ choices: Choices) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if target == nil {
                TextField("Title", text: $note.capture.title, axis: .vertical).font(.title3.weight(.semibold)).focused($focus, equals: .title)
                    .lineLimit(1...4)
                    .onChange(of: note.capture.title) { _, new in
                        guard new.contains("\n") else { return }
                        note.capture.title = new.replacing("\n", with: "")
                        focus = .notes
                    }
            }
            TextField(target == nil ? "Text" : "Add to the note", text: $note.capture.text, axis: .vertical).lineLimit(2...12).focused($focus, equals: .notes)
            if let link = capture.link { LinkCard(title: capture.linkTitle, address: NoteCapture.short(link), quote: capture.quote) }
            if !files.isEmpty { FileStrip(files: files) }
            if missed > 0 {
                Label(missed == 1 ? "One file couldn’t be read, so it isn’t included." : "\(missed) files couldn’t be read, so they aren’t included.", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(Palette.muted)
            }
            ChipFlow(spacing: 8) {
                Button { picksNote = true } label: {
                    chip(target?.title ?? "New Note", target == nil ? "square.and.pencil" : "note.text", tint: Palette.note, opens: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add to, \(target?.title ?? "New Note")")
                if target == nil {
                    Menu { listMenu(choices.snapshot) } label: {
                        chip(list.title(in: choices.snapshot), list.symbol, tint: list.tint)
                    }
                    .accessibilityLabel("List, \(list.title(in: choices.snapshot))")
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func choose(_ new: NoteSummary?) {
        guard new?.id != target?.id else { return }
        // Text has a title only in a note of its own. In another, all of it is text.
        if capture.link == nil, (new == nil) != (target == nil) {
            let c = note.capture
            if new == nil {
                note.capture = NoteCapture(text: c.text)
            } else {
                note.capture.text = c == capture ? c.whole : [c.title, c.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
                note.capture.title = ""
            }
        }
        target = new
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

    /// - Parameter opens: a sheet rather than a menu.
    private func chip(_ title: String, _ symbol: String, tint: Color, opens: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(tint).imageScale(.small)
            Text(title).foregroundStyle(Palette.ink).lineLimit(1)
            if opens { Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(Palette.metaIcon) }
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .frame(minHeight: 34)
        .background(Capsule().fill(Palette.pill))
        .contentShape(Capsule())
    }

    /// The to-do and the note go to the one chosen, whichever is made.
    @ViewBuilder private func listMenu(_ s: LibrarySnapshot) -> some View {
        let open = s.projects.filter(\.isOpen)
        Picker("List", selection: $list) {
            if choices?.hasInbox != false { Label("Inbox", systemImage: "tray").tag(ListID.inbox) }
            // Laid out as the lists are: projects in no area, then each area with its own.
            folderItems(in: NotePlace(), s)
            ForEach(open.filter { s.area($0.area) == nil }) { projectItems($0, s) }
        }
        ForEach(s.areas) { area in
            Section {
                Picker(area.title, selection: $list) {
                    Label(area.title, systemImage: areaSymbol(area.title)).tag(ListID.area(area.id))
                    folderItems(in: NotePlace(area: area.id), s)
                    ForEach(open.filter { $0.area == area.id }) { projectItems($0, s) }
                }
            }
        }
    }

    @ViewBuilder private func projectItems(_ p: Project, _ s: LibrarySnapshot) -> some View {
        Label(p.title, systemImage: "circle").tag(ListID.project(p.id))
        folderItems(in: NotePlace(project: p.id), s)
    }

    /// Only a note goes in a folder.
    @ViewBuilder private func folderItems(in place: NotePlace, _ s: LibrarySnapshot) -> some View {
        if isNote {
            ForEach(s.folderTree(in: place).map(\.folder)) { f in
                Label(s.path(of: f.id).map(\.name).joined(separator: " › "), systemImage: "folder").tag(ListID.folder(f.id))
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
        if when != nil {
            Divider()
            Button("Clear", systemImage: "xmark", role: .destructive) { when = nil }
        }
    }

    private var whenTitle: String {
        switch when {
        case nil: "When"
        case .anytime: "Anytime"
        case .day(let d, let evening): DayText.when(d, evening: evening, today: .today(), calendar: .current)
        }
    }

    private var whenSymbol: String {
        switch when {
        case .anytime: "menubar.rectangle"
        case .day(_, evening: true): "moon.fill"
        case .day(let d, _) where d == .today(): "star.fill"
        default: "calendar"
        }
    }

    private var whenTint: Color {
        switch when {
        case nil: Palette.metaIcon
        case .anytime: Palette.anytime
        case .day(_, evening: true): Palette.evening
        case .day(let d, _): d == .today() ? Palette.star : Palette.upcoming
        }
    }

    private func add() {
        guard !saving else { return }
        saving = true
        var new = note
        new.target = target?.id
        new.place = NotePlace(list)
        let made: New = isNote ? .note(new) : .todo(NewTodo(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                                            notes: details.trimmingCharacters(in: .whitespacesAndNewlines), list: list, when: when, tags: tags))
        Task {
            do {
                try await save(made)
                // Pictures can only be a note, so they say nothing about what's wanted next time.
                if files.isEmpty { defaults.set(isNote, forKey: Self.lastWasNote) }
            } catch {
                failure = (error as? ReplicaFailure).map { String(localized: $0.localizedStringResource) }
                    ?? (error as? AttachmentStore.Failure == .tooLarge ? "One of the files is too large. The most is 25 MB." : "Bureau couldn’t save it.")
                // Saved, it stays as it is until the sheet has gone, or a second tap would add another.
                saving = false
            }
        }
    }
}

/// A page as it goes in the note: its name, where it is, and what was selected on it.
private struct LinkCard: View {
    let title: String, address: String, quote: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "link").font(.subheadline.weight(.medium)).foregroundStyle(Palette.textButton)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.ink).lineLimit(2)
                    if title != address { Text(address).font(.caption).foregroundStyle(Palette.muted).lineLimit(1) }
                }
            }
            if !quote.isEmpty {
                Text(quote).font(.subheadline).foregroundStyle(Palette.muted).lineLimit(6)
                    .padding(.leading, 11)
                    .overlay(alignment: .leading) { Capsule().fill(Palette.metaIcon.opacity(0.4)).frame(width: 3) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.pill))
        .accessibilityElement(children: .combine)
    }
}

/// The images and files that go in the note, small.
private struct FileStrip: View {
    let files: [SharedFile]
    private let side: CGFloat = 84

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 8) {
                ForEach(files) { file in
                    Group { if file.isImage { SmallPicture(url: file.url, side: side) } else { label(file) } }
                        .frame(height: side)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityLabel(file.isImage ? "Image" : file.name)
                }
            }
        }
        .frame(height: side)
        .scrollIndicators(.hidden).scrollClipDisabled()
    }

    private func label(_ file: SharedFile) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "doc").font(.title2).foregroundStyle(Palette.metaIcon)
            Text(file.name).font(.subheadline).foregroundStyle(Palette.ink).lineLimit(2).multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: 220, maxHeight: .infinity)
        .background(Palette.pill)
    }
}

/// Read at the size it's shown, never whole.
private struct SmallPicture: View {
    let url: URL
    let side: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Palette.pill
            if let image { Image(decorative: image, scale: scale).resizable().scaledToFill() }
        }
        .frame(width: side, height: side)
        .task { image = await Reader.shared.read(url, pixels: Int(side * scale * 1.5)) }
    }

    /// One picture at a time, for the sake of an extension's memory.
    private actor Reader {
        static let shared = Reader()

        func read(_ url: URL, pixels: Int) -> CGImage? {
            Task.isCancelled ? nil : AttachmentStore.small(url, maxPixels: pixels)
        }
    }
}

/// The note to add it to: a new one, or one of the latest, or any other by its words.
private struct NotePick: View {
    let target: NoteSummary?
    let snapshot: LibrarySnapshot
    let notes: (String) async -> [NoteSummary]
    let pick: (NoteSummary?) -> Void
    @State private var query = ""
    @State private var found: [NoteSummary]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if query.isEmpty {
                        row("New Note", nil, "square.and.pencil", isOn: target == nil) { pick(nil) }
                    }
                    if let found, !found.isEmpty {
                        Section(query.isEmpty ? "Recent" : "") {
                            ForEach(found) { n in row(n.title, detail(n), "note.text", isOn: n.id == target?.id) { pick(n) } }
                        }
                    }
                }
                .listRowBackground(Palette.card)
            }
            .scrollContentBackground(.hidden).background(Palette.pane)
            .overlay { if found?.isEmpty == true, !query.isEmpty { ContentUnavailableView.search(text: query) } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search notes")
            .task(id: query) {
                // Not at every letter of a fast typist.
                if !query.isEmpty, (try? await Task.sleep(for: .milliseconds(120))) == nil { return }
                let latest = await notes(query)
                if !Task.isCancelled { found = latest }
            }
            .navigationTitle("Add To").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() } } }
        }
    }

    private func row(_ title: String, _ detail: String?, _ symbol: String, isOn: Bool, _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(Palette.note).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Palette.ink).lineLimit(1)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(Palette.muted).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if isOn { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Palette.textButton) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func detail(_ n: NoteSummary) -> String {
        let when = DayText.edited(n.editedAt, today: .today(), calendar: .current), place = snapshot.homeTitle(of: n.place)
        return [place, when].compactMap(\.self).joined(separator: " · ")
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
