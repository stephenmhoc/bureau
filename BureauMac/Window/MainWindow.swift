import BureauCore
import BureauKit
import SwiftUI

/// The main window: the glass sidebar of lists, and the chosen list (or search results) on an opaque page.
struct MainWindow: View {
    /// The main window's scene, for File › New Bureau Window.
    static let sceneID = "main"

    /// The list this window was opened to show, by `ListID.storageKey`, from "Open in New Window". Nil for an
    /// ordinary window, which shows the list it had last time.
    var opening: String? = nil

    @Environment(Library.self) private var library
    @Environment(AppModel.self) private var app
    @State private var model: WindowModel?
    /// The list shown, kept per window across launches.
    @SceneStorage("window.list") private var savedList = ""
    /// Settings › General › Move completed items to Logbook.
    @AppStorage(GeneralPreferences.logModeKey) private var logMode: ListSession.LogMode = .immediately
    /// Settings › General › Group to-dos in the Today list by project or area.
    @AppStorage(GeneralPreferences.groupTodayKey) private var groupToday = false

    var body: some View {
        Group {
            if let model {
                MainWindowContent(model: model)
            } else {
                Color.clear
            }
        }
        .onAppear {
            guard model == nil else { return }
            let m = WindowModel(library: library, app: app)
            m.session.logMode = logMode
            m.groupsToday = groupToday
            let key = savedList.isEmpty ? (opening ?? "") : savedList
            if let id = ListID(storageKey: key), id.exists(in: library.snapshot) { m.go(to: id) }
            model = m
        }
        .onChange(of: model?.list) { _, list in
            if let list { savedList = list.storageKey }
        }
        .onChange(of: logMode) { _, mode in model?.session.logMode = mode }
        .onChange(of: groupToday) { _, on in model?.groupsToday = on }
    }
}

extension ListID {
    /// How a window remembers its list: "today", "project:<id>", "area:<id>", "folder:<id>".
    var storageKey: String {
        switch self {
        case .inbox: "inbox"
        case .today: "today"
        case .upcoming: "upcoming"
        case .anytime: "anytime"
        case .logbook: "logbook"
        case .trash: "trash"
        case .allProjects: "all-projects"
        case .deadlines: "deadlines"
        case .repeating: "repeating"
        case .notes: "notes"
        case .handwritten: "handwritten"
        case .journal: "journal"
        case .area(let id): "area:" + id.uuidString
        case .project(let id): "project:" + id.uuidString
        case .folder(let id): "folder:" + id.uuidString
        }
    }

    init?(storageKey key: String) {
        if let id = (ListID.builtIn + ListID.goToOnly + [.notes, .handwritten, .journal]).first(where: { $0.storageKey == key }) { self = id; return }
        if key == "someday" { self = .anytime; return }   // there was one once
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let id = UUID(uuidString: parts[1]) else { return nil }
        switch parts[0] {
        case "area": self = .area(id)
        case "project": self = .project(id)
        case "folder": self = .folder(id)
        default: return nil
        }
    }
}

private struct MainWindowContent: View {
    @Bindable var model: WindowModel
    @Environment(Library.self) private var library
    @Environment(AppModel.self) private var app
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var quickFind = QuickFind()
    /// The part beside the sidebar.
    @State private var width: CGFloat = 0
    /// Whether the sidebar is hidden, kept per window across launches.
    @SceneStorage("window.sidebarHidden") private var sidebarHidden = false

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 320)
        } detail: {
            Group {
                if model.isSearching {
                    SearchResultsView(model: model)
                } else if model.list.isNotes {
                    NotesView(model: model)
                } else if let editor = model.noteEditor {
                    NotePane(editor: editor, showsHistory: $model.showsNoteHistory)
                } else {
                    TodoListView(model: model)
                        .id(model.list)
                }
            }
            .overlay(alignment: .bottom) { SelectionBar(model: model) }
            .popover(isPresented: Binding(get: { !model.taggingNotes.isEmpty }, set: { if !$0 { model.taggingNotes = [] } }), attachmentAnchor: .point(.top), arrowEdge: .bottom) {
                TagPicker(ids: model.taggingNotes, library: model.library, undo: model.undo)
            }
            .frame(minWidth: model.list.isNotes && !model.isSearching ? NotesView.minWidth : 460)
            .background(Palette.pane.ignoresSafeArea())
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .toolbar { toolbar }
        }
        .navigationTitle(model.isSearching ? "Search" : model.list.title(in: library.snapshot))
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onChange(of: model.searchPresented) { _, presented in
            if presented { searchFocused = true; model.searchPresented = false }
        }
        .overlay(alignment: .top) { quickFindOverlay }
        .animation(Motion.popover(reduce: reduceMotion), value: quickFind.isPresented)
        .onAppear { columns = sidebarHidden ? .detailOnly : .all }
        .onChange(of: columns) { _, c in sidebarHidden = c == .detailOnly }
        .onChange(of: model.list) { quickFind.dismiss() }
        .focusedSceneValue(\.windowModel, model)
        .focusedSceneValue(\.quickFind, quickFind)
        .focusedSceneValue(\.noteHost, NoteHostBox(model))
        .modifier(NightWindow(isNight: !model.isSearching && (model.list == .journal || model.noteEditor?.isNight == true)))
        .modifier(WindowEvents(model: model, quickFind: quickFind))
        .modifier(HistoryPresenter(model: model))
        .onAppear {
            app.reminders.openWindows += 1
            app.windows.add(model)
            // Back after going away without closing.
            if model.noteEditor == nil { model.followNoteSelection() }
        }
        .onDisappear {
            app.reminders.openWindows -= 1
            model.saveEdits()
            model.closeFound()
            model.closeNote()
        }
        .modifier(KeepsAgentRoster(app: app))
        .modifier(OutsideRequests(model: model, quickFind: quickFind))
        .onAppear { model.undo = undoManager }
        .onChange(of: undoManager) { _, new in model.undo = new }
        .sheet(item: $model.pasted) { pasted in
            PasteLinesSheet(lines: pasted.lines) { separate in model.resolvePaste(separate: separate) }
        }
        .alert("Complete Project?", isPresented: Binding(get: { model.completingProject != nil },
                                                         set: { if !$0 { model.completingProject = nil } })) {
            Button("Mark as Completed") { model.finishCompletingProject(cancelRemaining: false) }
            Button("Mark as Canceled") { model.finishCompletingProject(cancelRemaining: true) }
            Button("Cancel", role: .cancel) { model.completingProject = nil }
        } message: {
            let n = model.completingProject.map { id in library.snapshot.todos.filter { library.snapshot.projectID(of: $0) == id && $0.isOpen }.count } ?? 0
            Text("This project still has \(n) open to-do\(n == 1 ? "" : "s"). What should happen to \(n == 1 ? "it" : "them")?")
        }
        .modifier(DeleteListAlert(library: library, deleting: $model.deletingList) { model.deleteList($0) })
        .alert(purgeTitle, isPresented: Binding(get: { model.purging != nil }, set: { if !$0 { model.purging = nil } })) {
            Button(model.purging == .everything ? "Empty Trash" : "Delete", role: .destructive) { model.finishPurging() }
            Button("Cancel", role: .cancel) { model.purging = nil }
        } message: {
            Text("You can't undo this action.")
        }
        .alert("Something went wrong", isPresented: Binding(get: { (model.lastError ?? sharedError) != nil },
                                                           set: { if !$0 { model.lastError = nil; library.lastError = nil } })) {
            Button("OK") { model.lastError = nil; library.lastError = nil }
        } message: {
            Text(model.lastError ?? sharedError ?? "")
        }
        #if DEBUG
        .onAppear {
            SampleLaunchOptions.apply(to: model)
            // `-BureauSampleQuickFind "ro"`: Quick Find open with that typed.
            if UserDefaults.standard.bool(forKey: "BureauSampleData"), let q = UserDefaults.standard.string(forKey: "BureauSampleQuickFind") {
                quickFind.show(q)
            }
        }
        #endif
    }

    /// An error from a change no window's session made, for the window in use alone.
    private var sharedError: String? { appearsActive ? library.lastError : nil }

    /// Things' wording for emptying the Trash, and Finder's for deleting some of it.
    private var purgeTitle: String {
        switch model.purging {
        case .todos(let ids) where ids.count == 1: "Are you sure you want to delete this item immediately?"
        case .todos(let ids): "Are you sure you want to delete these \(ids.count) items immediately?"
        default: "Are you sure you want to remove all items in the Trash permanently?"
        }
    }

    /// Quick Find floats near the top of the window; a click anywhere else closes it.
    @ViewBuilder private var quickFindOverlay: some View {
        if quickFind.isPresented {
            ZStack(alignment: .top) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { quickFind.dismiss() }
                QuickFindPanel(quickFind: quickFind, model: model)
                    .padding(.top, 84)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }
        }
    }

    /// Right-aligned glass capsules, as in the mockups: New To-Do, then a 180pt search field. When, Move,
    /// Tags and Deadline are in the bar that appears with a selection (`SelectionBar`).
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if !model.isSearching, !model.list.isNotes, model.noteEditor != nil {
            ToolbarItem(placement: .navigation) {
                Button("Back", systemImage: "chevron.left") { model.leaveNote() }
                    .help("Back to \(model.list.title(in: library.snapshot)) (Esc)")
            }
        }
        ToolbarSpacer(.flexible)
        if let editor = model.shownEditor {
            if editor.isEditable {
                ToolbarItemGroup(placement: .primaryAction) { NoteFormatButtons(editor: editor) }
                ToolbarSpacer(.fixed)
            }
            if library.snapshot.note(editor.id)?.page != nil {
                ToolbarItem(placement: .primaryAction) { NotePageModePicker(editor: editor, room: width) }
                ToolbarSpacer(.fixed)
            }
            ToolbarItemGroup(placement: .primaryAction) { NoteHistoryButton(host: model) }
            ToolbarSpacer(.fixed)
            if editor.isEditable {
                ToolbarItemGroup(placement: .primaryAction) {
                    NoteShareButton(editor: editor)
                    PublishButton(editor: editor)
                }
                ToolbarSpacer(.fixed)
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("New To-Do", systemImage: "plus") { model.newTodo() }
                .help(model.showsNotes ? "New To-Do" : "New To-Do (⌘N)")
                .disabled(!model.canCreateTodo)
            Button("New Note", systemImage: "square.and.pencil") { model.newNote() }
                .help(model.showsNotes ? "New Note (⌘N)" : "New Note (⌃⌥⌘N)")
        }
        ToolbarSpacer(.fixed)
        ToolbarItem(placement: .primaryAction) {
            ToolbarSearchField(text: $model.searchText, focused: $searchFocused) { model.goToResults() }
        }
    }
}

/// What reaches a window from elsewhere: a clicked reminder, a menu command given with no window open, and its list
/// being deleted.
private struct OutsideRequests: ViewModifier {
    let model: WindowModel
    let quickFind: QuickFind
    @Environment(Library.self) private var library
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .onChange(of: app.reminders.revealing, initial: true) { _, id in
                // A reminder was clicked: the front window shows that to-do, open.
                guard id != nil, app.frontWindow.map({ $0 === model }) ?? true, let id = app.reminders.takeReveal() else { return }
                quickFind.dismiss()
                model.reveal(id)
                model.window?.deminiaturize(nil)
                model.window?.makeKeyAndOrderFront(nil)
            }
            .onChange(of: model.list.exists(in: library.snapshot)) { model.leaveIfListIsGone() }
            .onChange(of: model.openNoteIsGone) { model.leaveNoteIfGone() }
            .onChange(of: app.pendingCommand != nil, initial: true) { if let command = app.takePendingCommand() { command(model) } }
    }
}

/// The toolbar's search field: a magnifier and "Search" in a 180pt glass capsule. ⌘F focuses it; Esc clears it.
private struct ToolbarSearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    /// ↓ goes on into the results. False when there are none.
    let goToResults: () -> Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.muted)
            TextField("Search", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused(focused)
                .onKeyPress(.escape) {
                    text = ""
                    focused.wrappedValue = false
                    return .handled
                }
                .onKeyPress(.downArrow) { goToResults() ? .handled : .ignored }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear Search")
            }
        }
        .padding(.horizontal, 12)
        .frame(width: 180, height: 36)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search")
    }
}

/// Things' question when several lines are pasted into a new to-do.
private struct PasteLinesSheet: View {
    let lines: [String]
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Create \(lines.count) separate to-dos?")
                .font(.headline)
            Text("The text you pasted has \(lines.count) lines. Each line can become its own to-do.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(lines.prefix(6).enumerated()), id: \.offset) { _, line in
                    Label(line, systemImage: "square")
                        .lineLimit(1)
                }
                if lines.count > 6 {
                    Text("and \(lines.count - 6) more").foregroundStyle(.secondary).padding(.leading, 22)
                }
            }
            .font(.callout)
            HStack {
                Spacer()
                Button("Keep as One") { answer(false) }
                Button("Create \(lines.count) To-Dos") { answer(true) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
