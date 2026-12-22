import BureauKit
import SwiftUI

extension FocusedValues {
    /// The key window's screen, for the menu bar and keyboard shortcuts.
    @Entry var screen: ScreenModel?
}

/// The iPad's menu bar and hardware keyboard shortcuts: the Mac's, wherever they make sense.
struct BureauCommands: Commands {
    @FocusedValue(\.screen) private var screen

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New To-Do") { screen?.newTodo() }
                .keyboardShortcut("n")
                .disabled(screen == nil)
        }
    }
}
