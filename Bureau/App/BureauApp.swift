import BureauKit
import SwiftUI

@main
struct BureauApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app: AppModel
    /// Made here, not in a view: iOS also launches the app with no window, for a reminder's action or an intent.
    private let system: SystemIntegration

    init() {
        NoteFile.tidy()
        let app = Self.model()
        _app = State(initialValue: app)
        system = SystemIntegration(app: app)
        AppDelegate.system = system
    }

    private static func model() -> AppModel {
        #if DEBUG
        let d = UserDefaults.standard
        if d.bool(forKey: "BureauSampleKeyboard") { SampleKeyboard.connect() }
        if d.object(forKey: "BureauSampleShared") != nil || SharedSample.exists, let library = SampleData.sharedLibrary() { return AppModel(library: library) }
        if d.bool(forKey: "BureauSampleData"), let library = SampleData.library() { return AppModel(library: library) }
        #endif
        return AppModel()
    }

    var body: some Scene {
        // The iPad opens lists in windows of their own.
        WindowGroup(for: ListID.self) { $list in
            window(list)
                .environment(app)
                .onOpenURL { app.open($0) }
        }
        .commands { BureauCommands() }
    }

    @ViewBuilder private func window(_ list: ListID?) -> some View {
        #if DEBUG
        if let library = app.library, WidgetGallery.isWanted { WidgetGallery(library: library) }
        else if let library = app.library, ShareFormPreview.isWanted { ShareFormPreview(library: library) }
        else { RootView(opening: list) }
        #else
        RootView(opening: list)
        #endif
    }
}
