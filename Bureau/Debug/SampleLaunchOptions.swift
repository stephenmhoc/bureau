#if DEBUG
import BureauKit
import UIKit

/// Debug launch arguments for looking at a particular state with `-BureauSampleData YES`:
/// `-BureauSampleList inbox|today|…|lists|project:Q1 Roadmap`, `-BureauSampleOpen 2` (open the second row),
/// `-BureauSampleSelect 2,3`, `-BureauSampleNew YES`, `-BureauSampleType "Call Mom sat"` (into the new one), `-BureauSampleSearch YES`, `-BureauSampleEditor when`,
/// `-BureauSampleLandscape YES` (iPad).
@MainActor
enum SampleLaunchOptions {
    static func apply(to model: ScreenModel) {
        let d = UserDefaults.standard
        guard d.bool(forKey: "BureauSampleData") else { return }
        if d.bool(forKey: "BureauSampleLandscape") {
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
            }
        }
        let s = model.library.snapshot
        if let name = d.string(forKey: "BureauSampleList") {
            if name == "lists" { model.shown = nil }
            else if let id = (ListID.builtIn + ListID.goToOnly).first(where: { $0.title(in: s).lowercased() == name }) { model.go(to: id) }
            else if name.hasPrefix("project:"), let p = s.projects.first(where: { $0.title == name.dropFirst(8) }) { model.go(to: .project(p.id)) }
            else if name.hasPrefix("area:"), let a = s.areas.first(where: { $0.title == name.dropFirst(5) }) { model.go(to: .area(a.id)) }
        }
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
}
#endif
