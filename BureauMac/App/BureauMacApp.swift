import BureauKit
import SwiftUI

@main
struct BureauMacApp: App {
    @Environment(\.openWindow) private var openWindow
    @State private var model: AppModel
    @State private var quickEntry: QuickEntryController

    init() {
        let model = AppModel(library: Self.sampleLibrary())
        _model = State(initialValue: model)
        let quickEntry = QuickEntryController { model.library }
        _quickEntry = State(initialValue: quickEntry)
        // Quitting, logging out or relaunching for an update: SwiftUI doesn't promise views a chance to save.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                for window in model.windows.allObjects { window.saveEdits() }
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
                    }
                        .frame(minWidth: 600, minHeight: 420)
                }
            }
            .environment(model)
            .environment(quickEntry)
        }
        .onChange(of: model.attachments == nil) { _, gone in if gone { NoteOpened.clear() } }
        .onChange(of: model.reminders.revealing) { _, id in
            guard id != nil else { return }
            // A reminder was clicked with no window open. A click that launched Bureau may still get the one SwiftUI opens.
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                if model.reminders.revealing != nil, model.reminders.openWindows == 0 { openWindow(id: MainWindow.sceneID) }
            }
        }
        .defaultSize(width: 1100, height: 740)
        .windowToolbarStyle(.unified)
        .commands {
            BureauCommands(app: model)
            NoteCommands()
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…", action: Updates.check)
                    .disabled(!Updates.canCheck)
            }
            CommandGroup(after: .newItem) {
                Button("Quick Entry") { quickEntry.show() }
                    .keyboardShortcut(quickEntry.menuShortcut)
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
        .windowToolbarStyle(.unified)
        .commandsRemoved()

        Window("Keyboard Shortcuts", id: ShortcutsWindow.id) {
            ShortcutsWindow()
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
                .environment(model)
                .environment(quickEntry)
                // Disconnecting can happen here with no other window open.
                .onChange(of: model.attachments == nil) { _, gone in if gone { NoteOpened.clear() } }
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
