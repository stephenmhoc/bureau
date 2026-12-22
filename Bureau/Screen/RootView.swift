import BureauKit
import SwiftUI

/// A window: setting up when there's no server yet, otherwise the lists beside the list shown.
struct RootView: View {
    let opening: ListID?
    @Environment(AppModel.self) private var app

    var body: some View {
        switch app.state {
        case .notConnected: WelcomeView()
        case .ready(let library): MainView(library: library, opening: opening).id(ObjectIdentifier(library))
        case .failed(let reason):
            ContentUnavailableView("Bureau can’t open", systemImage: "exclamationmark.triangle", description: Text(reason))
        }
    }
}

/// Lists and the list shown: side by side on the iPad, one pushed on the other on the iPhone and in a small window.
struct MainView: View {
    @State private var model: ScreenModel
    @Environment(\.undoManager) private var undoManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    @SceneStorage("list") private var savedList: Data?
    @State private var restored = false
    private let opening: ListID?

    init(library: Library, opening: ListID?) {
        self.opening = opening
        _model = State(initialValue: ScreenModel(library: library, list: opening ?? .today))
    }

    var body: some View {
        NavigationSplitView {
            ListsView(model: model, fillsWindow: sizeClass == .compact)
                .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 360)
        } detail: {
            NavigationStack {
                if let list = model.shown { ListScreen(model: model).id(list) }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .environment(model.library)
        .modifier(EditorPresenter(model: model, onScreen: true))
        .sheet(isPresented: $model.isSearching) { SearchView(model: model) }
        .alert("Couldn’t make that change", isPresented: Binding(get: { model.session.lastError != nil },
                                                                 set: { if !$0 { model.session.lastError = nil } })) {
        } message: { Text(model.session.lastError ?? "") }
        .focusedSceneValue(\.screen, model)
        .modifier(RouteHandler(model: model, isRestored: restored))
        .onChange(of: undoManager, initial: true) { _, new in model.undo = new }
        .onAppear(perform: restore)
        .onChange(of: model.shown) { _, new in savedList = try? JSONEncoder().encode(new) }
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
