import AppKit
import BureauCore
import BureauKit

/// File › Print… (⌘P): the window's list as a plain checklist on paper — its title, then each section's heading and
/// to-dos with an empty or ticked box, their project or area, and deadline. File › Page Setup… (⇧⌘P) is AppKit's.
@MainActor
enum PrintList {
    static func print(_ model: WindowModel, window: NSWindow?) {
        let text = attributedText(for: model)
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 1))
        view.textStorage?.setAttributedString(text)
        view.isEditable = false
        view.sizeToFit()
        let op = NSPrintOperation(view: view, printInfo: info)
        op.jobTitle = model.isSearching ? "Search" : model.list.title(in: model.library.snapshot)
        if let window {
            op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            op.run()
        }
    }

    static func pageSetup(window: NSWindow?) {
        let layout = NSPageLayout()
        if let window {
            layout.beginSheet(using: NSPrintInfo.shared, on: window) { _ in }
        } else {
            layout.runModal()
        }
    }

    /// So that mine don't run on from what agents finished.
    private static func logbookDay(_ section: ListSection, _ model: WindowModel) -> String? {
        guard model.list == .logbook, case .day(let d) = section.kind else { return nil }
        return DayText.logbook(d, today: model.library.today, calendar: model.library.calendar)
    }

    static func attributedText(for model: WindowModel) -> NSAttributedString {
        let s = model.library.snapshot
        let out = NSMutableAttributedString()
        func add(_ string: String, _ font: NSFont, _ colour: NSColor = .black, after: CGFloat = 4) {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacing = after
            p.headIndent = 18
            out.append(NSAttributedString(string: string + "\n", attributes: [.font: font, .foregroundColor: colour, .paragraphStyle: p]))
        }
        // What's on screen, and the rest of Today when it's folded: the search results in their groups, All Projects' projects, or the list.
        let title = model.isSearching ? "Results for “\(model.searchText)”" : model.list.title(in: s)
        add(title, .systemFont(ofSize: 20, weight: .bold), after: 12)
        if model.list == .allProjects, !model.isSearching {
            for group in model.library.projectGroups() where !group.active.isEmpty {
                if let area = group.area { add(area.title, .systemFont(ofSize: 13, weight: .semibold), .darkGray, after: 6) }
                for p in group.active { add("○  \(p.title.isEmpty ? "New Project" : p.title)", .systemFont(ofSize: 12)) }
                add("", .systemFont(ofSize: 4))
            }
        }
        let sections: [(kind: ListSection.Kind?, title: String?, todos: [Todo])] = model.isSearching
            ? SearchGroup.make(model.visibleTodos, library: model.library).map { (nil, $0.title, $0.todos) }
            : model.unfolded.sections.map { ($0.kind, $0.title ?? logbookDay($0, model), $0.todos) }
        for section in sections where !section.todos.isEmpty {
            if let title = section.title {
                add(title, .systemFont(ofSize: 13, weight: .semibold), .darkGray, after: 6)
            }
            for t in section.todos {
                let box = t.state == .completed ? "☑" : t.state == .canceled ? "☒" : "☐"
                var line = "\(box)  \(t.title.isEmpty ? "New To-Do" : t.title)"
                var meta: [String] = []
                if let p = s.projectID(of: t), let title = s.project(p)?.title, !model.isSearching, model.list != .project(p), section.kind != .project(p) { meta.append(title) }
                else if let a = t.area, let title = s.area(a)?.title, !model.isSearching, model.list != .area(a), section.kind != .area(a) { meta.append(title) }
                if section.kind == .finishedByAgents, let agent = t.completedBy?.agentName, let at = t.completedAt {
                    meta.append("\(AgentStyle.name(agent)), \(DayText.edited(at, today: model.library.today, calendar: model.library.calendar))")
                }
                if let d = t.deadline { meta.append("Deadline \(d.description)") }
                if !meta.isEmpty { line += "  —  " + meta.joined(separator: ", ") }
                add(line, .systemFont(ofSize: 12))
            }
            add("", .systemFont(ofSize: 4))
        }
        return out
    }
}
