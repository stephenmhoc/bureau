#if DEBUG
import BureauKit
import UIKit

/// Debug launch arguments for looking at a particular state with `-BureauSampleData YES`:
/// `-BureauSampleList inbox|today|…|lists|project:Q1 Roadmap|area:Work|blog:Personal` (or todos, notes), `-BureauSampleOpen 2` (open the second row), `-BureauSampleRest YES` (Today unfolded),
/// `-BureauSampleSelect 2,3`, `-BureauSampleNew YES`, `-BureauSampleType "Call Mom sat"` (into the new one), `-BureauSampleSearch YES`, `-BureauSampleEditor when`,
/// `-BureauSampleLandscape YES` (iPad). Notes: `-BureauSampleNote Offsite` opens one, with `-BureauSampleTyping YES` for the
/// keyboard and `-BureauSampleScroll 300`; `-BureauSampleBody One/nTwo_words` gives it that text, `-BureauSampleLong 100` makes it that many KB, `-BureauSampleNewNote YES`,
/// `-BureauSampleImages YES` adds a photo and a file to it, `-BureauSampleHistory YES|many|offline|old|loading|empty` opens History, `-BureauSampleConflict YES`, `-BureauSampleGone YES` (deleted elsewhere), `-BureauSampleNoNotes YES` and
/// `-BureauSampleFind review` (opened by a search), `-BureauSampleTags YES` (its Tags), `-BureauSampleQuery review` (typed in Search or a list of notes),
/// `-BureauSampleTypeInNote " >>pl"` types at its end, or in its first table with `-BureauSampleInTable YES`, `-BureauSampleLink YES` opens the link sheet, and `-BureauSamplePublish YES` (its publish sheet; the blogs are `SamplePublishing`'s).
@MainActor
enum SampleLaunchOptions {
    /// What's typed in a search field as it appears.
    static var query: String { UserDefaults.standard.bool(forKey: "BureauSampleData") ? UserDefaults.standard.string(forKey: "BureauSampleQuery") ?? "" : "" }

    static func apply(to model: ScreenModel) {
        let d = UserDefaults.standard
        HitchMonitor.startIfAsked()
        guard d.bool(forKey: "BureauSampleData") else { return }
        if d.bool(forKey: "BureauSampleLandscape") {
            Task {
                // The window isn't ready to turn before it's on screen.
                try? await Task.sleep(for: .milliseconds(500))
                for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
                }
            }
        }
        SampleAgents.fill(model.library)
        let s = model.library.snapshot
        if let name = d.string(forKey: "BureauSampleList") {
            if name == "lists" { model.shown = nil }
            else if let id = (ListID.builtIn + ListID.goToOnly + ListID.noteLists(in: s)).first(where: { $0.title(in: s).lowercased() == name || $0.token == name }) { model.go(to: id) }
            else if name.hasPrefix("project:"), let p = s.projects.first(where: { $0.title == name.dropFirst(8) }) { model.go(to: .project(p.id)) }
            else if name.hasPrefix("area:"), let a = s.areas.first(where: { $0.title == name.dropFirst(5) }) { model.go(to: .area(a.id)) }
            else if name.hasPrefix("folder:"), let f = s.folders.first(where: { $0.title == name.dropFirst(7) }) { model.go(to: .folder(f.id)) }
            else if let part = name.split(separator: ":").first, let a = s.areas.first(where: { name == "\(part):\($0.title)" }) {
                let parts: [Substring: ListID] = ["todos": .areaTodos(a.id), "notes": .areaNotes(a.id), "blog": .areaBlog(a.id)]
                if let id = parts[part] { model.go(to: id) }
            }
        }
        notes(d, model)
        if d.bool(forKey: "BureauSampleRest") { model.session.showsRest = true }
        let rows = model.content.allTodos
        let open = d.integer(forKey: "BureauSampleOpen")
        if rows.indices.contains(open - 1) { model.open(rows[open - 1].id) }
        for n in (d.string(forKey: "BureauSampleSelect") ?? "").split(separator: ",").compactMap({ Int($0) }) where rows.indices.contains(n - 1) {
            model.select(rows[n - 1].id)
        }
        if d.bool(forKey: "BureauSampleNew") { model.newTodo() }
        if let text = d.string(forKey: "BureauSampleType") { model.updateDraft { $0.title = text } }
        if d.bool(forKey: "BureauSampleSearch") { model.isSearching = true }
        let kinds: [String: EditorRequest.Kind] = ["when": .when, "deadline": .deadline, "move": .move, "tags": .tags, "repeat": .repeatRule]
        if let kind = d.string(forKey: "BureauSampleEditor").flatMap({ kinds[$0] }), let first = rows.first {
            model.edit(kind, model.draft != nil ? nil : [model.openTodo ?? first.id])
        }
    }

    private static func notes(_ d: UserDefaults, _ model: ScreenModel) {
        let library = model.library
        if d.bool(forKey: "BureauSampleNoNotes") { library.deleteNotes(library.snapshot.notes.map(\.id)) }
        if d.bool(forKey: "BureauSampleNewNote") { model.newNote() }
        guard let title = d.string(forKey: "BureauSampleNote")?.replacingOccurrences(of: "_", with: " "), let note = library.snapshot.notes.first(where: { $0.title == title }) else { return }
        if let body = d.string(forKey: "BureauSampleBody"), let session = library.noteSession(note.id) {
            session.edit(text: body.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "/n", with: "\n"))
            session.save()
        }
        let kilobytes = d.integer(forKey: "BureauSampleLong")
        if kilobytes > 0, let session = library.noteSession(note.id) {
            session.edit(text: String(repeating: note.body + "\n", count: kilobytes * 1024 / max(1, note.body.utf8.count)))
            session.save()
        }
        model.reveal(note: note.id, finding: d.string(forKey: "BureauSampleFind").map { SearchWords($0) })
        guard let editor = model.note else { return }
        if d.bool(forKey: "BureauSampleImages") { SamplePictures.add(to: editor, library) }
        if d.bool(forKey: "BureauSampleTyping") { editor.page.focus(editor.view) }
        if d.bool(forKey: "BureauSampleConflict") {
            editor.session.edit(text: note.body.replacingOccurrences(of: "Two days", with: "Three days"), from: note.body.replacingOccurrences(of: "Two days", with: "Some days"))
        }
        if let state = d.string(forKey: "BureauSampleHistory") { editor.showHistory(library, SampleRevisionTrouble(state: state, real: SampleRevisions(library: library))) }
        let y = d.double(forKey: "BureauSampleScroll")
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if let typed = d.string(forKey: "BureauSampleTypeInNote")?.replacingOccurrences(of: "_", with: " ") {
                editor.page.focus(editor.view)
                editor.view.selectedRange = NSRange(location: editor.view.text.utf16.count, length: 0)
                let table = (editor.view.text as NSString).range(of: "\n|").location
                if d.bool(forKey: "BureauSampleInTable"), table != NSNotFound { editor.tables.open(.init(1, 2), at: table + 1, .all) }
                for c in typed { if editor.tables.isOpen { editor.view.cell.insertText(String(c)) } else { editor.view.insertText(String(c)) } }
            }
            if d.bool(forKey: "BureauSampleLink") { editor.format(.link) }
            if d.bool(forKey: "BureauSamplePublish") { model.noteRequest = NoteRequest(kind: .publish, notes: [note.id]) }
            if d.bool(forKey: "BureauSampleTags") { model.editTags(ofNotes: [note.id]) }
            if y > 0 { editor.view.setContentOffset(CGPoint(x: 0, y: y), animated: false) }
            if d.bool(forKey: "BureauSampleGone") { library.deleteNotes([note.id]) }
        }
    }
}
#endif
