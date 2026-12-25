import BureauKit
import SwiftUI

@main
struct BureauMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var model: AppModel
    @State private var quickEntry: QuickEntryController
    @State private var quickNote: QuickNoteController
    /// Made here, so an answer given in a notification that launches Bureau still arrives.
    private let notices: AgentNotices

    init() {
        let model = AppModel(library: Self.sampleLibrary())
        _model = State(initialValue: model)
        notices = AgentNotices(app: model, store: .standard)
        notices.follow()
        let quickNote = QuickNoteController(app: model)
        _quickNote = State(initialValue: quickNote)
        let quickEntry = QuickEntryController(onQuickNote: { quickNote.toggle() }) { model.library }
        _quickEntry = State(initialValue: quickEntry)
        MacAppDelegate.quickNote = quickNote
        MacAppDelegate.quickEntry = quickEntry
        // Quitting, logging out or relaunching for an update: SwiftUI doesn't promise views a chance to save.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                for window in model.windows.allObjects { window.saveEdits() }
                quickNote.close()
                NoteEditor.saveAll()
                NoteOpened.clear()
                quickEntry.saveDrafts()
            }
        }
        // Before sleep, so nothing typed waits on a Mac that may not wake for days.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated { NoteEditor.saveAll() }
        }
        NoteOpened.clear()
        Updates.start()
        GeneralPreferences.startAfterLaunch(model)
    }

    var body: some Scene {
        // A window can be opened on one list (Open in New Window); the value is its `ListID.storageKey`.
        WindowGroup(id: MainWindow.sceneID, for: String.self) { $opening in
            Group {
                switch model.state {
                case .ready(let library):
                    MainWindow(opening: opening)
                        .environment(library)
                case .notConnected:
                    ConnectPlaceholder()
                case .failed(let reason):
                    ContentUnavailableView {
                        Label("Bureau Can't Open", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(reason)
                    } actions: {
                        Button("Try Again", action: model.reopen)
                        // The way out when trying again doesn't help: disconnecting is there, under Sync.
                        SettingsLink { Text("Settings…") }
                    }
                        .frame(minWidth: 600, minHeight: 420)
                }
            }
            .environment(model)
            .environment(quickEntry)
        }
        .onChange(of: ObjectIdentifier(quickNote), initial: true) {
            quickNote.openWindow = { openWindow(id: NoteWindow.sceneID, value: $0) }
            quickNote.openMainWindow = { openWindow(id: MainWindow.sceneID) }
            OpenedLinks.openNote = quickNote.openWindow
            OpenedLinks.openList = { openWindow(id: MainWindow.sceneID, value: $0.storageKey) }
            OpenedLinks.openMain = quickNote.openMainWindow
            OpenedLinks.openSettings = { NSApp.activate(); openSettings() }
            // The one that launched Bureau may have come first.
            if model.pendingSetupLink != nil { OpenedLinks.openSettings() }
        }
        .onChange(of: model.reminders.revealing) { _, id in
            guard id != nil else { return }
            // A reminder was clicked with no window open. A click that launched Bureau may still get the one SwiftUI opens.
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                if model.reminders.revealing != nil, model.reminders.openWindows == 0 { openWindow(id: MainWindow.sceneID) }
            }
        }
        .defaultSize(width: 1100, height: 740)
        // The app delegate opens links; SwiftUI would make a new window for each.
        .handlesExternalEvents(matching: [])
        .windowToolbarStyle(.unified)
        .commands {
            BureauCommands(app: model, quickNote: quickNote)
            NoteCommands(quickNote: quickNote)
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…", action: Updates.check)
                    .disabled(!Updates.canCheck)
            }
            CommandGroup(after: .newItem) {
                Button("Quick Entry") { quickEntry.show() }
                    .keyboardShortcut(quickEntry.menuShortcut(.quickEntry))
                    .disabled(model.library == nil)
                Button("Quick Note") { quickNote.show() }
                    .keyboardShortcut(quickEntry.menuShortcut(.quickNote))
                    .disabled(model.library == nil)
            }
            CommandGroup(after: .toolbar) {
                Button("Sync Now", action: model.syncNow)
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .disabled(model.connection == nil)
            }
        }

        WindowGroup("Note", id: NoteWindow.sceneID, for: UUID.self) { $note in
            if case .ready(let library) = model.state {
                NoteWindow(id: note).environment(library).environment(model)
            } else {
                ConnectPlaceholder()
            }
        }
        .defaultSize(width: 640, height: 680)
        .handlesExternalEvents(matching: [])
        .windowToolbarStyle(.unified)
        .commandsRemoved()

        Window("Keyboard Shortcuts", id: ShortcutsWindow.id) {
            ShortcutsWindow()
        }
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
                .environment(model)
                .environment(quickEntry)
        }
    }

    /// DEBUG only: `-BureauSampleData YES` runs on an in-memory sample library, never the real database.
    private static func sampleLibrary() -> Library? {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "BureauSampleData") { return SampleData.library() }
        #endif
        return nil
    }
}

/// Shown until Bureau is connected to a server.
struct ConnectPlaceholder: View {
    var body: some View {
        ContentUnavailableView {
            Label("Connect Bureau", systemImage: "checkmark.circle")
        } description: {
            Text("Connect Bureau to your server in Settings.")
        } actions: {
            SettingsLink { Text("Open Settings…") }
        }
        .frame(minWidth: 600, minHeight: 420)
    }
}
