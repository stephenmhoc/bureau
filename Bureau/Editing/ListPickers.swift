import BureauKit
import SwiftUI

/// Moves to the Inbox, an area, a project or one of its headings. Type to filter.
struct MovePicker: View {
    let request: EditorRequest
    let model: ScreenModel
    let inPopover: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlight: Int?

    private struct Destination: Identifiable {
        var title: String
        var symbol: String
        var tint: Color
        var level: Int
        /// The project or area it's in, shown when filtering hides them.
        var parent: String?
        var place: TodoPlacement
        var id: TodoPlacement { place }
    }

    private var all: [Destination] {
        let s = model.library.snapshot
        var out = model.library.syncsInbox ? [Destination(title: "Inbox", symbol: "tray", tint: Palette.blue, level: 0, place: .inbox)] : []
        func add(_ p: Project, level: Int, area: String?) {
            let title = p.title.isEmpty ? "New Project" : p.title
            out.append(Destination(title: title, symbol: "circle", tint: Palette.blue, level: level, parent: area, place: .project(p.id)))
            for h in s.headings where h.project == p.id && !h.archived {
                out.append(Destination(title: h.title, symbol: "text.line.first.and.arrowtriangle.forward", tint: Palette.metaIcon, level: level + 1,
                                       parent: title, place: .project(p.id, heading: h.id)))
            }
        }
        for p in s.projects where p.area == nil && p.isOpen { add(p, level: 0, area: nil) }
        for a in s.areas {
            let title = a.title.isEmpty ? "New Area" : a.title
            out.append(Destination(title: title, symbol: areaSymbol(a.title), tint: Palette.metaIcon, level: 0, place: .area(a.id)))
            for p in s.projects where p.area == a.id && p.isOpen { add(p, level: 1, area: title) }
        }
        return out
    }

    private var shown: [Destination] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        let found = all.filter { $0.title.localizedStandardContains(q) }
        func starts(_ d: Destination) -> Bool { d.title.range(of: q, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }
        // The ones that start with it first, so Return is most likely right.
        return (found.filter(starts) + found.filter { !starts($0) }).map { var d = $0; d.level = 0; return d }
    }

    /// The list a single to-do is in, to go there.
    private var home: ListID? {
        guard request.todos.count == 1, let place = model.values(of: request).first?.place else { return nil }
        let list: ListID? = switch place {
        case .project(let id, _): .project(id)
        case .area(let id): .area(id)
        default: nil
        }
        return list == model.session.list ? nil : list
    }

    var body: some View {
        let list = shown, places = Set(model.values(of: request).map(\.place))
        PickerFrame(title: "Move", prompt: "Search lists", query: $query, inPopover: inPopover, isLong: true,
                    highlighted: highlight.flatMap { list.indices.contains($0) ? AnyHashable(list[$0].id) : nil }, onKey: { key in
            if key == .enter { if let highlight, list.indices.contains(highlight) { move(list[highlight].place) } }
            else { highlight = highlight.moved(key, of: list.count) }
        }) {
            if query.isBlank, let home {
                PickerRow(title: "Show “\(home.title(in: model.library.snapshot))”", symbol: "arrow.up.right", tint: Palette.textButton) {
                    dismiss()
                    model.go(to: home)
                }
                Rectangle().fill(Palette.separator).frame(height: 0.5).padding(.horizontal, 10).padding(.vertical, 4)
            }
            ForEach(Array(list.enumerated()), id: \.element.id) { i, d in
                PickerRow(title: d.title, symbol: d.symbol, tint: d.tint, detail: query.isBlank ? nil : d.parent,
                          isOn: places == [d.place], isHighlighted: i == highlight) { move(d.place) }
                    .padding(.leading, CGFloat(d.level) * 22)
                    .id(d.id)
            }
            if list.isEmpty { PickerNote(text: "No list matches “\(query)”") }
        }
        .onChange(of: query) { highlight = query.isBlank ? nil : 0 }
    }

    private func move(_ place: TodoPlacement) {
        model.choose(place: place, for: request)
        dismiss()
    }
}

/// Tags to put on or take off, staying open for more. Typing finds one or makes a new one.
struct TagPicker: View {
    let request: EditorRequest
    let model: ScreenModel
    let inPopover: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlight: Int?
    @State private var changes = 0

    var body: some View {
        let tags = model.values(of: request).map(\.tags)
        // "Work" and "work" are one tag.
        let all = Dictionary((tags.flatMap(\.self) + model.library.allTags).map { ($0.lowercased(), $0) }) { a, _ in a }.values
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let q = query.trimmingCharacters(in: .whitespaces)
        let found = q.isEmpty ? all : all.filter { $0.localizedStandardContains(q) }
        let isNew = !q.isEmpty && !all.contains { $0.caseInsensitiveCompare(q) == .orderedSame }
        let count = found.count + (isNew ? 1 : 0)
        PickerFrame(title: "Tags", prompt: "Search or add a tag", symbol: "tag", query: $query, inPopover: inPopover, isLong: true,
                    highlighted: highlight.flatMap { found.indices.contains($0) ? AnyHashable(found[$0]) : nil }, done: "Done", onKey: { key in
            if key != .enter { highlight = highlight.moved(key, of: count); return }
            guard let i = highlight else { dismiss(); return }
            if found.indices.contains(i) { toggle(found[i], tags) } else if isNew { toggle(q, tags) }
        }) {
            ForEach(Array(found.enumerated()), id: \.element) { i, tag in
                let on = tags.count { has($0, tag) }
                PickerRow(title: tag, symbol: on == 0 ? "tag" : "tag.fill", tint: on == 0 ? Palette.metaIcon : Palette.blue,
                          detail: on > 0 && on < tags.count ? "\(on) of \(tags.count)" : nil, isOn: on > 0 && on == tags.count,
                          isHighlighted: i == highlight) { toggle(tag, tags) }
                    .id(tag)
            }
            if isNew {
                PickerRow(title: "New Tag “\(q)”", symbol: "plus", tint: Palette.textButton, isHighlighted: highlight == found.count) { toggle(q, tags) }
            }
            if all.isEmpty, q.isEmpty { PickerNote(text: "Type a name to make your first tag.") }
        }
        .sensoryFeedback(.selection, trigger: changes)
        .onChange(of: query) { highlight = query.isBlank ? nil : 0 }
        .onDisappear { if changes > 0 { model.finished(with: request.todos) } }
    }

    private func has(_ tags: [String], _ tag: String) -> Bool { tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } }

    private func toggle(_ tag: String, _ tags: [[String]]) {
        let on = !tags.allSatisfy { has($0, tag) }
        withAnimation(EditMotion.chip) { model.choose(tag: tag, on: on, for: request) }
        changes += 1
        query = ""
    }
}

/// Repeat in words ("every 2 weeks on mon", "monthly on the last fri", "3 days after done"), or a usual one.
struct RepeatPicker: View {
    let request: EditorRequest
    let model: ScreenModel
    let inPopover: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlight: Int?

    private static let presets = ["every day", "every weekday", "every week", "every month", "every year"].compactMap(RepeatRule.parse)

    var body: some View {
        let values = model.values(of: request)
        let current = Set(values.map(\.rule)).count == 1 ? values.first?.rule : nil
        let typed = RepeatRule.parse(query)
        let canStop = values.contains(where: \.isRepeating)
        let count = Self.presets.count + (canStop ? 1 : 0)
        let isPreset = current.map { c in Self.presets.contains { $0.summary == c.summary } } ?? false
        PickerFrame(title: "Repeat", prompt: "Every 2 weeks on Monday", symbol: "repeat", query: $query, inPopover: inPopover, onKey: { key in
            if !query.isBlank {
                if key == .enter, let typed { choose(typed) }
            } else if key == .enter {
                if let highlight { choose(highlight < Self.presets.count ? Self.presets[highlight] : nil) }
            } else {
                highlight = highlight.moved(key, of: count)
            }
        }) {
            if !query.isBlank {
                if let typed {
                    PickerRow(title: typed.summary, symbol: "repeat", tint: Palette.blue, detail: typed.reminder.map { DayText.time($0) },
                              isHighlighted: true) { choose(typed) }
                } else {
                    PickerNote(text: "Try “every 2 weeks”, “monthly on the 1st” or “3 days after done”.")
                }
            } else {
                if let current, !isPreset {
                    PickerRow(title: current.summary, symbol: "repeat", tint: Palette.blue, isOn: true) { dismiss() }
                }
                ForEach(Array(Self.presets.enumerated()), id: \.offset) { i, rule in
                    PickerRow(title: rule.summary, symbol: "repeat", isOn: current?.summary == rule.summary, isHighlighted: i == highlight) { choose(rule) }
                }
                if canStop {
                    PickerRow(title: "Don’t Repeat", symbol: "xmark", isHighlighted: highlight == Self.presets.count) { choose(nil) }
                }
            }
        }
        .onChange(of: query) { highlight = nil }
    }

    private func choose(_ rule: RepeatRule?) {
        model.choose(rule: rule, for: request)
        dismiss()
    }
}
