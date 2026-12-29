import BureauKit
import SwiftUI

/// A window: setting up when there's no server yet, otherwise the lists beside the list shown.
struct RootView: View {
    let opening: ListID?
    @Environment(AppModel.self) private var app
    @AppStorage(PreferenceKeys.appearance) private var appearance: AppAppearance = .automatic
    @Environment(\.scenePhase) private var phase
    @State private var showsSettings = false

    var body: some View {
        Group {
            switch app.state {
            case .notConnected: WelcomeView()
            case .ready(let library):
                MainView(library: library, opening: opening).id(ObjectIdentifier(library))
                    .modifier(OpenedSetupLink())
            case .failed(let reason):
                ContentUnavailableView {
                    Label("Bureau can’t open", systemImage: "exclamationmark.triangle")
                } description: { Text(reason) } actions: {
                    Button("Try Again", action: app.reopen).buttonStyle(.borderedProminent)
                    Button("Settings") { showsSettings = true }
                }
                .buttonBorderShape(.capsule)
                // The way out when trying again doesn't help: disconnecting is there.
                .sheet(isPresented: $showsSettings) { SettingsView() }
            }
        }
        .onChange(of: app.failure == nil) { showsSettings = false }
        // Whom to-dos can be given to, for the menus.
        .task(id: AgentRosterMoment(isActive: phase == .active, isConnected: app.connection != nil)) { if phase == .active { await AgentRoster.shared.refresh(app) } }
        .preferredColorScheme(appearance.colorScheme)
    }
}

private struct AgentRosterMoment: Equatable { var isActive: Bool, isConnected: Bool }

/// Lists and the list shown. The iPhone and small windows push one onto the other; the iPad has the lists in a panel
/// beside the list, or over it when it's held upright.
struct MainView: View {
    /// A new one makes the iPhone's stack anew.
    @State private var stackID = 0
    @State private var model: ScreenModel
    @Environment(AppModel.self) private var app
    @Environment(\.undoManager) private var undoManager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SceneStorage("list") private var savedList: Data?
    @SceneStorage("note") private var savedNote: String?
    @AppStorage(PreferenceKeys.logMode) private var logMode: ListSession.LogMode = .immediately
    @AppStorage(PreferenceKeys.groupToday) private var groupToday = false
    @State private var restored = false
    private let opening: ListID?

    init(library: Library, opening: ListID?) {
        self.opening = opening
        _model = State(initialValue: ScreenModel(library: library, list: opening ?? .today))
    }

    var body: some View {
        Group {
            if sizeClass == .compact { stack } else { GeometryReader { columns(isWide: $0.size.width >= 1000) } }
        }
        .environment(model.library)
        .modifier(EditorPresenter(model: model))
        .modifier(NotePresenter(model: model))
        .sheet(isPresented: $model.isSearching) { SearchView(model: model) }
        .alert("Couldn’t make that change", isPresented: Binding(get: { model.session.lastError != nil },
                                                                 set: { if !$0 { model.session.lastError = nil } })) {
        } message: { Text(model.session.lastError ?? "") }
        .alert("Complete Project?", isPresented: Binding(get: { model.completingProject != nil },
                                                         set: { if !$0 { model.completingProject = nil } }), presenting: model.completingProject) { id in
            Button("Mark as Completed") { afterQuestion { model.finishCompletingProject(id, cancelRemaining: false) } }
            Button("Mark as Canceled") { afterQuestion { model.finishCompletingProject(id, cancelRemaining: true) } }
            Button("Cancel", role: .cancel) { model.completingProject = nil }
        } message: { _ in
            let n = model.completingProject.map { model.library.openTodos(inProject: $0).count } ?? 0
            Text("This project still has \(n) open to-do\(n == 1 ? "" : "s"). What should happen to \(n == 1 ? "it" : "them")?")
        }
        .alert("That Link Can’t Be Opened", isPresented: Binding(get: { model.missingLink != nil }, set: { if !$0 { model.missingLink = nil } })) {} message: { Text(model.missingLink ?? "") }
        .modifier(DeleteListAlert(library: model.library, deleting: $model.deletingList) { ref, keeps in afterQuestion { model.deleteList(ref, keepingContents: keeps) } })
        .focusedSceneValue(\.screen, model)
        .modifier(RouteHandler(model: model, isRestored: restored))
        .onChange(of: undoManager, initial: true) { _, new in model.undo = new }
        .onChange(of: logMode, initial: true) { _, new in model.session.logMode = new }
        .onChange(of: groupToday, initial: true) { _, new in model.session.groupsToday = new }
        .onAppear { app.screens.add(model); restore() }
        .onChange(of: model.shown) { _, new in
            savedList = try? JSONEncoder().encode(new)
            withAnimation(Motion.rows(reduce: reduceMotion)) { model.showsSidebar = false }
        }
        .onChange(of: model.noteID) { _, new in savedNote = new?.uuidString }
        .onChange(of: model.session.list) { model.followSession(isCompact: sizeClass == .compact) }
        .onChange(of: model.shown.map { $0.exists(in: model.library) }) { model.followSession(isCompact: sizeClass == .compact) }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background else { return }
            // This window's, which may be closing while another stays on screen.
            model.flushEdits()
            model.library.saveNotes()
            // Whatever was being dragged isn't any more.
            model.dragEnded(); model.putDown()
        }
        // A wide window always shows a list.
        .onChange(of: sizeClass, initial: true) { _, new in
            if new == .compact { model.showsNotesBeside = false } else if model.shown == nil { model.shown = .today }
        }
    }

    /// The iPhone's stack ignores going back while a question is still on its way out, and would stay on a list that's gone.
    /// So an answer that may take the list shown away waits until it is, and a stack that stayed all the same is made anew.
    private func afterQuestion(_ answer: @escaping () -> Void) {
        guard sizeClass == .compact else { return answer() }
        Task {
            // It takes under half a second.
            for _ in 0..<40 where UIApplication.isShowingQuestion { try? await Task.sleep(for: .milliseconds(25)) }
            answer()
            try? await Task.sleep(for: .milliseconds(700))
            if let depth = UIApplication.stackDepth, depth > path.count + 1 { stackID += 1 }
        }
    }

    private var stack: some View {
        NavigationStack(path: Binding(get: { path }, set: { go(back: $0) })) {
            ListsView(model: model, fillsWindow: true).environment(app).environment(model.library)
                .navigationDestination(for: Place.self) { place in
                    Group {
                        switch place {
                        case .list(let list) where list.isNotes: NoteListScreen(model: model, list: list, fillsWindow: true).id(list)
                        case .list(let list): ListScreen(model: model, list: list, fillsWindow: true).id(list)
                        case .note(let id, let depth): NoteDestination(model: model, id: id, depth: depth).id(id)
                        }
                    }
                    // Said again here: launched in the background for a notification's Reply, SwiftUI can draw a pushed screen
                    // before what's around the stack reaches it, and stops the app for want of the library.
                    .environment(app).environment(model.library)
                }
        }
        .id(stackID)
    }

    /// What the iPhone's stack holds: a list, folders opened from it, a note over it, and any it links to that were followed, one over the other.
    private enum Place: Hashable { case list(ListID), note(UUID, depth: Int) }

    private var path: [Place] {
        guard let list = model.shown else { return [] }
        let lists = (model.listTrail + [list]).map(Place.list)
        guard model.note != nil else { return lists }
        return lists + model.noteStack.map(\.id).enumerated().map { .note($1, depth: $0) }
    }

    private func go(back new: [Place]) {
        let notes = new.count { if case .note = $0 { true } else { false } }
        if notes == 0 { model.closeNote() } else if notes <= model.trail.count { model.leaveNote(to: notes - 1) }
        // Swiped back from a list, to the one under it or to all of them.
        if new.count - notes <= model.listTrail.count { model.leaveList(to: new.count - notes - 1) }
    }

    private func columns(isWide: Bool) -> some View {
        HStack(spacing: 0) {
            if isWide { sidebar }
            ZStack {
                if let list = model.shown {
                    Group {
                        if list.isNotes { NotesPane(model: model, list: list, hidesSidebar: !isWide) } else {
                            ZStack {
                                ListScreen(model: model, list: list, fillsWindow: false, hidesSidebar: !isWide).accessibilityHidden(model.note != nil)
                                NoteOver(model: model)
                            }
                        }
                    }
                    .id(list)
                    .transition(.opacity.animation(.easeOut(duration: 0.12)))
                }
            }
            .frame(maxWidth: .infinity)
            // Nothing behind the lists can be reached while they cover it.
            .accessibilityHidden(!isWide && model.showsSidebar)
        }
        .background((model.shown == .journal ? Palette.night : Palette.pane).ignoresSafeArea())
        .overlay {
            if !isWide { drawer }
        }
    }

    private var sidebar: some View {
        ListsView(model: model, fillsWindow: false)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .background {
                let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
                shape.fill(Palette.sidebar).overlay { shape.strokeBorder(Palette.rim, lineWidth: 0.5) }
            }
            .frame(width: 300)
            .padding(.leading, 10).padding(.top, 10).padding(.bottom, 10)
            .ignoresSafeArea(.container, edges: .bottom)
    }

    /// The panel sliding in over the list, from its button or the screen's edge.
    private var drawer: some View {
        ZStack(alignment: .leading) {
            if model.showsSidebar {
                Color.black.opacity(0.18).ignoresSafeArea()
                    .onTapGesture { withAnimation(Motion.rows(reduce: reduceMotion)) { model.showsSidebar = false } }
                    .transition(.opacity)
                    .accessibilityLabel("Close Lists")
                    .accessibilityAddTraits(.isButton)
                sidebar
                    .accessibilityAction(.escape) { withAnimation(Motion.rows(reduce: reduceMotion)) { model.showsSidebar = false } }
                    .shadow(color: .black.opacity(0.2), radius: 30, y: 10)
                    .transition(reduceMotion ? .opacity : .move(edge: .leading))
                    .gesture(DragGesture(minimumDistance: 20).onEnded { g in
                        if g.translation.width < -50 { withAnimation(Motion.rows(reduce: reduceMotion)) { model.showsSidebar = false } }
                    })
            } else {
                Color.clear.frame(width: 18).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 12).onEnded { g in
                        if g.translation.width > 40 { withAnimation(Motion.rows(reduce: reduceMotion)) { model.showsSidebar = true } }
                    })
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func restore() {
        guard !restored else { return }
        restored = true
        let savedNote = savedNote
        if opening == nil, let savedList, let list = try? JSONDecoder().decode(ListID?.self, from: savedList) { model.shown = list }
        if opening == nil, model.shown != nil, let id = savedNote.flatMap(UUID.init(uuidString:)) { model.openNote(id) }
        #if DEBUG
        SampleLaunchOptions.apply(to: model)
        #endif
    }
}

/// A note pushed onto the iPhone's stack. It keeps its editor, so the page is still there as it slides away.
private struct NoteDestination: View {
    let model: ScreenModel
    @State private var editor: NoteEditor?
    @State private var back: String

    /// - Parameter depth: how many notes are under it. An iPad's window made narrow puts them all on the stack at once.
    init(model: ScreenModel, id: UUID, depth: Int) {
        self.model = model
        let open = model.noteStack
        _editor = State(initialValue: open.indices.contains(depth) && open[depth].id == id ? open[depth] : nil)
        _back = State(initialValue: model.noteBackTitle(from: depth))
    }

    var body: some View {
        if let editor { NoteScreen(model: model, editor: editor, back: back, fillsWindow: true) } else { Palette.pane.ignoresSafeArea() }
    }
}

private extension UIApplication {
    private static var front: UIViewController? {
        let scenes = shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow?.rootViewController
    }

    /// Whether an alert is up in the window in front, or still on its way out.
    static var isShowingQuestion: Bool {
        var top = front
        while let next = top?.presentedViewController { top = next }
        return top is UIAlertController
    }

    /// How many screens the window's stack really has, whatever it was told.
    static var stackDepth: Int? {
        func find(_ c: UIViewController) -> UINavigationController? { c as? UINavigationController ?? c.children.lazy.compactMap(find).first }
        return front.flatMap(find)?.viewControllers.count
    }
}
