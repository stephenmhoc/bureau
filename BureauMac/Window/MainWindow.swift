import BureauCore
import BureauKit
import SwiftUI

/// The main window: the glass sidebar of lists, and the chosen list (or search results) on an opaque page.
struct MainWindow: View {
    @Environment(Library.self) private var library
    @State private var model: WindowModel?

    var body: some View {
        Group {
            if let model {
                MainWindowContent(model: model)
            } else {
                Color.clear
            }
        }
        .onAppear {
            if model == nil { model = WindowModel(library: library) }
        }
    }
}

private struct MainWindowContent: View {
    @Bindable var model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager
    @FocusState private var searchFocused: Bool
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 214, ideal: 248, max: 320)
                // The mockups' plain sidebar button at the panel's trailing edge, level with the traffic lights,
                // in place of the system's glass one.
                .toolbar(removing: .sidebarToggle)
                .toolbar {
                    ToolbarSpacer(.flexible)
                    ToolbarItem {
                        Button("Hide Sidebar", systemImage: "sidebar.left") { withAnimation { columns = .detailOnly } }
                            .help("Hide Sidebar (⌃⌘S)")
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
        } detail: {
            Group {
                if model.isSearching {
                    SearchResultsView(model: model)
                } else {
                    TodoListView(model: model)
                        .id(model.list)
                }
            }
            .frame(minWidth: 460)
            .background(Palette.pane.ignoresSafeArea())
            .toolbar { toolbar }
        }
        .navigationTitle(model.isSearching ? "Search" : model.list.title(in: library.snapshot))
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .onChange(of: model.searchPresented) { _, presented in
            if presented { searchFocused = true; model.searchPresented = false }
        }
        .focusedSceneValue(\.windowModel, model)
        .modifier(WindowEvents(model: model))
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
        .alert("Something went wrong", isPresented: Binding(get: { library.lastError != nil },
                                                           set: { if !$0 { library.lastError = nil } })) {
            Button("OK") { library.lastError = nil }
        } message: {
            Text(library.lastError ?? "")
        }
        #if DEBUG
        .onAppear { SampleLaunchOptions.apply(to: model) }
        #endif
    }

    /// Right-aligned glass capsules, as in the mockups: New To-Do, then a 180pt search field. When and Move live in
    /// the menus, shortcuts and context menus.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if columns == .detailOnly {
            ToolbarItem(placement: .navigation) {
                Button("Show Sidebar", systemImage: "sidebar.left") { withAnimation { columns = .all } }
                    .help("Show Sidebar (⌃⌘S)")
            }
        }
        ToolbarSpacer(.flexible)
        ToolbarItem(placement: .primaryAction) {
            Button("New To-Do", systemImage: "plus") { model.newTodo() }
                .help("New To-Do (⌘N)")
                .disabled(!model.canCreateTodo)
        }
        ToolbarSpacer(.fixed)
        ToolbarItem(placement: .primaryAction) {
            ToolbarSearchField(text: $model.searchText, focused: $searchFocused)
        }
    }
}

/// The toolbar's search field: a magnifier and "Search" in a 180pt glass capsule. ⌘F focuses it; Esc clears it.
private struct ToolbarSearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding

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
