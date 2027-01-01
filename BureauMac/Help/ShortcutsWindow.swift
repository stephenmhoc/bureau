import SwiftUI

/// Help ▸ Keyboard Shortcuts: every shortcut on one page, as Things' cheat sheet.
struct ShortcutsWindow: View {
    static let id = "keyboard-shortcuts"

    private let groups: [(String, [(String, String)])] = [
        ("Create", [("New To-Do", "⌘N"), ("New To-Do Below Selection", "Space"), ("New Heading", "⇧⌘N"),
                    ("New Heading with Selection", "⌥⇧⌘N"), ("New Project", "⌥⌘N"), ("New Note", "⌘N in Notes, ⌃⌥⌘N"), ("Quick Note", "⌃⌥N"), ("New Window", "⌃⌘N")]),
        ("Edit", [("Open", "Return"), ("Close", "Esc"), ("Complete", "⌘K"), ("Cancel", "⌥⌘K"), ("Duplicate", "⌘D"),
                  ("Delete", "⌫ or ⌘⌫"), ("Move Up / Down", "⌘↑ / ⌘↓"), ("Log Completed", "⇧⌘Y"), ("Empty Trash", "⇧⌘⌫"), ("Undo / Redo", "⌘Z / ⇧⌘Z")]),
        ("Dates", [("When", "⌘S"), ("Start Today", "⌘T"), ("Start This Evening", "⌘E"), ("Clear When", "⌘R"),
                   ("A Day Later / Earlier", "⌃] / ⌃["), ("Deadline", "⇧⌘D"), ("Repeat", "⇧⌘R"), ("Focus", "⇧⌘F")]),
        ("Organise", [("Tags", "⇧⌘T"), ("Checklist", "⇧⌘C"), ("Move", "⇧⌘M")]),
        ("In a Note", [("Title / Heading / Subheading / Body", "⇧⌘T / ⇧⌘H / ⇧⌘J / ⇧⌘B"), ("Bold / Italic", "⌘B / ⌘I"), ("Strikethrough", "⇧⌘X"),
                       ("Add or Edit Link", "⌘K"), ("Link to a Note", ">>"), ("Open Link", "⌘-click"), ("Checklist", "⇧⌘L"), ("Bulleted / Numbered List", "⇧⌘7 / ⇧⌘9"), ("Quote", "⌘'"),
                       ("Indent / Outdent", "Tab / ⇧Tab"), ("Insert Table", "⌥⌘T"), ("Next / Previous Cell", "Tab / ⇧Tab"), ("Line Break in a Cell", "⌥Return"), ("Zoom", "⌘+ / ⌘- / ⌘0"), ("Find in Note", "⌘F"), ("Back to the List", "Esc")]),
        ("Go", [("Inbox … Logbook", "⌘1 … ⌘5"), ("All Notes", "⌘6"), ("Show in Area", "⌘L"), ("Quick Find", "⌘F or start typing"), ("Search", "⌥⌘F"), ("Show the Rest of Today", "⌃⌘R"), ("Show Sidebar", "⌃⌘S")]),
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
