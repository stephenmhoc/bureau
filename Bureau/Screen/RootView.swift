import BureauKit
import SwiftUI

/// A window: setting up when there's no server yet, otherwise the lists beside the list shown.
struct RootView: View {
    let opening: ListID?
    @Environment(AppModel.self) private var app
    @AppStorage(PreferenceKeys.appearance) private var appearance: AppAppearance = .automatic

    var body: some View {
        Group {
            switch app.state {
            case .notConnected: WelcomeView()
            case .ready(let library):
                MainView(library: library, opening: opening).id(ObjectIdentifier(library))
                    .alert("Bureau Is Already Connected", isPresented: Binding(get: { app.pendingSetupLink != nil }, set: { if !$0 { app.pendingSetupLink = nil } })) {
                    } message: {
                        Text("A setup link was opened. To use it, disconnect in Settings › Sync first, then open it again.")
                    }
            case .failed(let reason):
                ContentUnavailableView {
                    Label("Bureau can’t open", systemImage: "exclamationmark.triangle")
                } description: { Text(reason) } actions: { Button("Try Again", action: app.reopen) }
            }
        }
        .preferredColorScheme(appearance.colorScheme)
    }
}

/// Lists and the list shown. The iPhone and small windows push one onto the other; the iPad has the lists in a panel
/// beside the list, or over it when it's held upright.
struct MainView: View {
    @State private var model: ScreenModel
    @Environment(\.undoManager) private var undoManager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SceneStorage("list") private var savedList: Data?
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
        .sheet(isPresented: $model.isSearching) { SearchView(model: model) }
        .alert("Couldn’t make that change", isPresented: Binding(get: { model.session.lastError != nil },
                                                                 set: { if !$0 { model.session.lastError = nil } })) {
        } message: { Text(model.session.lastError ?? "") }
        .alert("Complete Project?", isPresented: Binding(get: { model.completingProject != nil },
                                                         set: { if !$0 { model.completingProject = nil } })) {
            Button("Mark as Completed") { model.finishCompletingProject(cancelRemaining: false) }
            Button("Mark as Canceled") { model.finishCompletingProject(cancelRemaining: true) }
            Button("Cancel", role: .cancel) { model.completingProject = nil }
        } message: {
            let n = model.completingProject.map { model.library.openTodos(inProject: $0).count } ?? 0
            Text("This project still has \(n) open to-do\(n == 1 ? "" : "s"). What should happen to \(n == 1 ? "it" : "them")?")
        }
        .focusedSceneValue(\.screen, model)
        .modifier(RouteHandler(model: model, isRestored: restored))
        .onChange(of: undoManager, initial: true) { _, new in model.undo = new }
        .onChange(of: logMode, initial: true) { _, new in model.session.logMode = new }
        .onChange(of: groupToday, initial: true) { _, new in model.session.groupsToday = new }
        .onAppear(perform: restore)
        .onChange(of: model.shown) { _, new in
            savedList = try? JSONEncoder().encode(new)
            withAnimation(Motion.rows(reduce: reduceMotion)) { model.showsSidebar = false }
        }
        .onChange(of: model.session.list) { model.followSession(isCompact: sizeClass == .compact) }
        .onChange(of: model.shown.map { $0.exists(in: model.library.snapshot) }) { model.followSession(isCompact: sizeClass == .compact) }
        .onChange(of: scenePhase) { _, phase in
            // Whatever was being dragged isn't any more.
            if phase == .background { model.dragEnded(); model.putDown() }
        }
        // A wide window always shows a list.
        .onChange(of: sizeClass, initial: true) { _, new in if new != .compact, model.shown == nil { model.shown = .today } }
    }

    private var stack: some View {
        NavigationStack(path: Binding(get: { model.shown.map { [$0] } ?? [] }, set: { model.shown = $0.last })) {
            ListsView(model: model, fillsWindow: true)
                .navigationDestination(for: ListID.self) { ListScreen(model: model, list: $0, fillsWindow: true).id($0) }
        }
    }

    private func columns(isWide: Bool) -> some View {
        HStack(spacing: 0) {
            if isWide { sidebar }
            ZStack {
                if let list = model.shown {
                    ListScreen(model: model, list: list, fillsWindow: false, hidesSidebar: !isWide)
                        .id(list)
                        .transition(.opacity.animation(.easeOut(duration: 0.12)))
                }
            }
            .frame(maxWidth: .infinity)
            // Nothing behind the lists can be reached while they cover it.
            .accessibilityHidden(!isWide && model.showsSidebar)
        }
        .background(Palette.pane.ignoresSafeArea())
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
        if opening == nil, let savedList, let list = try? JSONDecoder().decode(ListID?.self, from: savedList) { model.shown = list }
        #if DEBUG
        SampleLaunchOptions.apply(to: model)
        #endif
    }
}
