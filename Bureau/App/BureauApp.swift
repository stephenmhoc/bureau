import BureauKit
import SwiftUI

@main
struct BureauApp: App {
    @State private var app: AppModel

    init() {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "BureauSampleData"), let library = SampleData.library() {
            _app = State(initialValue: AppModel(library: library))
            return
        }
        #endif
        _app = State(initialValue: AppModel())
    }

    var body: some Scene {
        // The iPad opens lists in windows of their own.
        WindowGroup(for: ListID.self) { $list in
            RootView(opening: list)
                .environment(app)
        }
        .commands { BureauCommands() }
    }
}
