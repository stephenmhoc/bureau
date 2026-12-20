import SwiftUI

/// Help ▸ Keyboard Shortcuts: every shortcut on one page, as Things' cheat sheet.
struct ShortcutsWindow: View {
    static let id = "keyboard-shortcuts"

    private let groups: [(String, [(String, String)])] = [
        ("Create", [("New To-Do", "⌘N"), ("New To-Do Below Selection", "Space"), ("New Heading", "⇧⌘N"),
                    ("New Heading with Selection", "⌥⇧⌘N"), ("New Project", "⌥⌘N"), ("New Window", "⌃⌘N")]),
        ("Edit", [("Open", "Return"), ("Close", "Esc"), ("Complete", "⌘K"), ("Cancel", "⌥⌘K"), ("Duplicate", "⌘D"),
                  ("Delete", "⌫ or ⌘⌫"), ("Move Up / Down", "⌘↑ / ⌘↓"), ("Log Completed", "⇧⌘Y"), ("Empty Trash", "⇧⌘⌫"), ("Undo / Redo", "⌘Z / ⇧⌘Z")]),
        ("Dates", [("When", "⌘S"), ("Start Today", "⌘T"), ("Start This Evening", "⌘E"), ("Clear When", "⌘R"),
                   ("Start Someday", "⌘O"), ("A Day Later / Earlier", "⌃] / ⌃["), ("Deadline", "⇧⌘D"), ("Repeat", "⇧⌘R")]),
        ("Organise", [("Tags", "⇧⌘T"), ("Checklist", "⇧⌘C"), ("Move", "⇧⌘M")]),
        ("Go", [("Inbox … Logbook", "⌘1 … ⌘6"), ("Show in Area", "⌘L"), ("Quick Find", "⌘F or start typing"), ("Search", "⌥⌘F"), ("Show Sidebar", "⌃⌘S")]),
    ]

    var body: some View {
        ScrollView {
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                ForEach(groups, id: \.0) { group in
                    GridRow {
                        Text(group.0).font(.headline).padding(.top, 10)
                    }
                    ForEach(group.1, id: \.0) { item in
                        GridRow {
                            Text(item.0)
                            Text(item.1).foregroundStyle(.secondary).monospaced()
                        }
                    }
                }
            }
            .padding(24)
        }
        .frame(minWidth: 380, minHeight: 480)
    }
}
