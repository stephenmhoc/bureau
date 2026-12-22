import BureauKit
import Foundation

/// Where a to-do's card was opened in its list. The card stays there until it closes, as in Things, even once its
/// to-do belongs elsewhere: checked and logged, or put off until tomorrow.
struct CardSpot {
    /// The section it was in, as it was then, in case it was the only to-do there.
    private let section: ListSection
    private let sectionsAbove: [ListSection.Kind]
    private let rowsAbove: [UUID]

    /// Nil when the list doesn't show the to-do.
    init?(of id: UUID, in content: ListContent) {
        guard let s = content.sections.firstIndex(where: { $0.todos.contains { $0.id == id } }) else { return nil }
        section = content.sections[s]
        sectionsAbove = content.sections[..<s].map(\.kind)
        rowsAbove = section.todos.prefix { $0.id != id }.map(\.id)
    }

    /// `content` with the to-do at this spot, below the nearest to-do that was above it and is still there.
    func placing(_ todo: Todo, in content: ListContent) -> ListContent {
        var c = content
        for i in c.sections.indices.reversed() where c.sections[i].todos.contains(where: { $0.id == todo.id }) {
            c.sections[i].todos.removeAll { $0.id == todo.id }
            // A group that's only there for this to-do waits until the card closes. A project's headings always show.
            if case .heading = c.sections[i].kind { continue }
            if c.sections[i].todos.isEmpty, c.sections[i].kind != section.kind { c.sections.remove(at: i) }
        }
        if !c.sections.contains(where: { $0.kind == section.kind }) {
            var empty = section
            empty.todos = []
            let above = c.sections.lastIndex { sectionsAbove.contains($0.kind) }
            c.sections.insert(empty, at: above.map { $0 + 1 } ?? 0)
        }
        let s = c.sections.firstIndex { $0.kind == section.kind }!
        let above = c.sections[s].todos.lastIndex { rowsAbove.contains($0.id) }
        c.sections[s].todos.insert(todo, at: above.map { $0 + 1 } ?? 0)
        return c
    }
}
