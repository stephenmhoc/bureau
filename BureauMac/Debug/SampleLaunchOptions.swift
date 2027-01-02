#if DEBUG
import AppKit
import BureauKit

/// Debug launch arguments for looking at a particular state, e.g. for screenshots:
/// `-BureauSampleList upcoming|inbox|…|project:Q1 Roadmap`, `-BureauSampleOpen 2` (open the second row), `-BureauSampleRest YES` (Today unfolded),
/// `-BureauSampleSearch "review"`, `-BureauSamplePopover when` (on the first row), `-BureauSampleHistory YES` (the
/// first row's History).
@MainActor
enum SampleLaunchOptions {
    /// `-BureauSampleSettings claude-code|muse|nightly|everyone`: Settings › Agents, on that page. With
    /// `-BureauSampleDid YES`, What It Did over it; `-BureauSampleServer off|old`, as with cloud agents off or an older server.
    static var agentPage: AgentsSettings.Page? {
        UserDefaults.standard.string(forKey: "BureauSampleSettings").map { $0 == "everyone" ? .everyone : .agent($0) }
    }

    static func apply(to model: WindowModel) {
        let d = UserDefaults.standard
        guard d.bool(forKey: "BureauSampleData") else { return }
        if agentPage != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                SettingsPanes.show(.agents)
            }
        }
        let s = model.library.snapshot
        if let name = d.string(forKey: "BureauSampleList") {
            let lists: [String: ListID] = ["inbox": .inbox, "today": .today, "upcoming": .upcoming, "anytime": .anytime,
                                           "logbook": .logbook, "trash": .trash,
                                           "notes": .notes, "handwritten": .handwritten, "journal": .journal]
            if let id = lists[name] { model.go(to: id) }
            else if name.hasPrefix("project:"), let p = s.projects.first(where: { $0.title == name.dropFirst(8) }) { model.go(to: .project(p.id)) }
            else if name.hasPrefix("area:"), let a = s.areas.first(where: { $0.title == name.dropFirst(5) }) { model.go(to: .area(a.id)) }
            else if name.hasPrefix("folder:"), let f = s.folders.first(where: { $0.title == name.dropFirst(7) }) { model.go(to: .folder(f.id)) }
            // `-BureauSampleList blog:Personal`, and so for todos and notes.
            else if let part = name.split(separator: ":").first, let a = s.areas.first(where: { name == "\(part):\($0.title)" }) {
                let parts: [Substring: ListID] = ["todos": .areaTodos(a.id), "notes": .areaNotes(a.id), "blog": .areaBlog(a.id)]
                if let id = parts[part] { model.go(to: id) }
            }
        }
        // `-BureauSampleThen notes`: another list a moment later, as after a click.
        if let then = d.string(forKey: "BureauSampleThen") {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1500))
                model.go(to: then == "notes" ? .notes : .today)
            }
        }
        // `-BureauSampleNote Offsite`: that note open, over the list or beside its column.
        if let title = d.string(forKey: "BureauSampleNote"), let n = s.notes(in: .notes).first(where: { $0.title.hasPrefix(title) }) { model.openNoteOverList(n.id) }
        // `-BureauSamplePageMode page|text|both`: how a handwritten one is shown.
        if let mode = d.string(forKey: "BureauSamplePageMode").flatMap(PageMode.init) { NoteEditor.setPageMode(mode) }
        // `-BureauSampleTypeInNote " >>pl"` types at its end, or in its first table with `-BureauSampleInTable YES`, and `-BureauSampleLink YES` opens ⌘K's popover, on the last word.
        if d.string(forKey: "BureauSampleTypeInNote") != nil || d.bool(forKey: "BureauSampleLink") {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1200))
                guard let editor = model.noteEditor else { return }
                editor.focusText()
                let s = editor.page.string as NSString, word = s.range(of: " ", options: .backwards)
                editor.page.setSelectedRange(NSRange(location: s.length, length: 0))
                let table = s.range(of: "\n|").location
                if d.bool(forKey: "BureauSampleInTable"), table != NSNotFound { editor.tables.open(.init(1, 2), at: table + 1, .all) }
                let field: NSTextView = editor.tables.isOpen ? editor.page.cell : editor.page
                for c in d.string(forKey: "BureauSampleTypeInNote") ?? "" { field.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
                if d.bool(forKey: "BureauSampleLink") {
                    if word.location != NSNotFound { editor.page.setSelectedRange(NSRange(location: NSMaxRange(word), length: s.length - NSMaxRange(word))) }
                    editor.linking.pasteboard = NSPasteboard.withUniqueName()
                    editor.perform(.link)
                }
            }
        }
        // `-BureauSamplePublish YES`: with its publish sheet. The blogs are `SamplePublishing`'s.
        if d.bool(forKey: "BureauSamplePublish") {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1200))
                model.noteEditor?.publish()
            }
        }
        // `-BureauSampleNoteHistory YES`: History open beside it.
        model.showsNoteHistory = d.bool(forKey: "BureauSampleNoteHistory")
        // `-BureauSampleImages YES`: a picture and a file at the top of it, and `-BureauSampleCursor 40` puts the cursor there.
        if d.bool(forKey: "BureauSampleImages"), let editor = model.noteEditor, let store = editor.files.store {
            Task { @MainActor in
                let image = NSImage(size: NSSize(width: 900, height: 420), flipped: false) { r in
                    NSGradient(colors: [NSColor.systemOrange, .systemPink, .systemIndigo])?.draw(in: r, angle: 35)
                    NSColor.white.withAlphaComponent(0.85).setFill()
                    NSBezierPath(ovalIn: NSRect(x: 620, y: 230, width: 120, height: 120)).fill()
                    return true
                }
                guard let data = image.tiffRepresentation, let picture = try? await store.addImage(data, to: editor.id, alt: "Sunset over the venue"),
                      let file = try? await store.addFile(Data("agenda".utf8), name: "Agenda.pdf", mime: "application/pdf", to: editor.id) else { return }
                editor.insert(text: "The plan is in \(file.markdown), with times.\n\n\(picture.markdown)\n\n", at: NSRange())
                if let at = d.string(forKey: "BureauSampleCursor").flatMap(Int.init) {
                    editor.focusText()
                    try? await Task.sleep(for: .milliseconds(300))
                    editor.page.setSelectedRange(NSRange(location: at, length: 0))
                }
                if d.bool(forKey: "BureauSampleSelectImage") {
                    editor.focusText()
                    editor.page.setSelectedRange((editor.text as NSString).range(of: picture.markdown))
                }
            }
        }
        if d.bool(forKey: "BureauSampleRest") { model.session.showsRest = true }
        let rows = model.content.allTodos
        if model.list == .trash {
            let items = model.library.trashItems(), n = d.integer(forKey: "BureauSampleOpen")
            if n > 0, n <= items.count { model.toggleTrash(items[n - 1].id) }
        } else if d.integer(forKey: "BureauSampleOpen") > 0, d.integer(forKey: "BureauSampleOpen") <= rows.count {
            model.open(rows[d.integer(forKey: "BureauSampleOpen") - 1].id)
        }
        // `-BureauSampleSelect 3`: the third row selected, as after a click.
        if d.integer(forKey: "BureauSampleSelect") > 0, d.integer(forKey: "BureauSampleSelect") <= rows.count {
            model.selection = [rows[d.integer(forKey: "BureauSampleSelect") - 1].id]
        }
        // `-BureauSampleOpenTitled "Compare three"`: the to-do whose title starts so, open. `-BureauSampleSendBack YES` with the comment.
        if let title = d.string(forKey: "BureauSampleOpenTitled"), let t = s.todos.first(where: { $0.title.hasPrefix(title) }) {
            model.open(t.id)
            if d.bool(forKey: "BureauSampleSendBack") { model.beginSendingBack(t.id) }
        }
        if let q = d.string(forKey: "BureauSampleSearch") {
            model.searchPresented = true
            model.searchText = q
            // `-BureauSampleFound Offsite`: the result whose title starts so, chosen, and `-BureauSampleScope handwritten` only that kind.
            if let scope = d.string(forKey: "BureauSampleScope").flatMap(SearchScope.init) { model.searchScope = scope }
            if let found = d.string(forKey: "BureauSampleFound") {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(1500))
                    let id = model.library.search(q).first { $0.title.hasPrefix(found) }?.id ?? model.library.searchNotes(q).first { $0.title.hasPrefix(found) }?.id
                    model.selection = Set([id].compactMap { $0 })
                    _ = model.goToResults()
                }
            }
        }
        if let kind = d.string(forKey: "BureauSamplePopover"), let first = rows.first {
            let kinds: [String: EditorPopover.Kind] = ["when": .when, "deadline": .deadline, "move": .move, "tags": .tags, "repeat": .repeatRule]
            if let k = kinds[kind] {
                if model.expanded == nil, !d.bool(forKey: "BureauSampleNoSelect") { model.selection = [first.id] }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    model.popover = EditorPopover(kind: k, anchor: model.expanded ?? first.id)
                }
            }
        }
        if d.bool(forKey: "BureauSampleNew") { model.newTodo() }
        if d.bool(forKey: "BureauSampleHistory"), let first = rows.first { model.showHistory(of: first.ref) }
        if let typed = d.string(forKey: "BureauSampleType") {
            // Keys typed into the window as if from the keyboard, through the same event path (Type Travel).
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                guard let w = model.window else { return }
                for ch in typed {
                    let s = String(ch)
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: w.windowNumber, context: nil, characters: s,
                                                    charactersIgnoringModifiers: s, isARepeat: false, keyCode: 0) {
                            NSApp.postEvent(e, atStart: false)
                        }
                    }
                }
            }
        }
        // `-BureauSampleQuickNote YES`: Quick Note, with something in it. `blank` for an empty one.
        if let quick = d.string(forKey: "BureauSampleQuickNote") {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(800))
                if quick == "blank" { MacAppDelegate.quickNote?.newNote(); return }
                _ = MacAppDelegate.quickNote?.newNote(NoteCapture(text: "Call with the venue\nThe **Old Lifeboat House** has the week after Easter.\n\n- [x] Ask about the deposit\n- [ ] Send the dates to Priya\n- [ ] Book the train"))
            }
        }
        if d.bool(forKey: "BureauSampleDark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if let size = d.string(forKey: "BureauSampleSize")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            // For screenshots beside the mockups: the window at an exact size.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                guard let w = model.window else { return }
                w.setFrame(NSRect(x: 80, y: 80, width: size[0], height: size[1]), display: true)
            }
        }
    }
}
#endif
