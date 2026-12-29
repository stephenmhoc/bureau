import BureauAgent
import BureauCore
import Foundation

/// A project, or several to-dos, written as Markdown:
///
///     # Title
///     when: fri
///     due: 2027-03-01
///     What it's for.
///     ## Heading
///     - To-do
///       when: fri
///       due: 2027-01-05
///       repeat: every 2 weeks
///       tags: errand, home
///       A line of notes.
///       - A step
public enum ToDoText {
    /// The arguments of `add_project` or `add_todos`, or those of JSON given instead.
    public static func read(_ text: String) throws -> Fields {
        if text.first(where: { !$0.isWhitespace }) == "{" { return try json(text) }
        var out: Fields = [:], notes: [String] = [], todos: [Fields] = [], heading: String?
        func after(_ s: Substring, _ marks: [String]) -> String? {
            marks.first { s.hasPrefix($0) }.map { s.dropFirst($0.count).trimmingCharacters(in: .whitespaces) }
        }
        let bullets = ["-", "*", "+"].flatMap { ["\($0) [ ] ", "\($0) "] }
        func isDone(_ s: Substring) -> Bool { ["- [x] ", "* [x] ", "+ [x] "].contains { s.lowercased().hasPrefix($0) } }
        /// An empty line within notes, which belongs to them if more follows.
        var gap = false
        for (i, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let bare = line.drop { $0 == " " || $0 == "\t" }, isIndented = bare.startIndex != line.startIndex
            if bare.isEmpty { gap = true; continue }
            let space = gap ? "\n\n" : "\n"
            gap = false
            if !isIndented {
                if let title = after(bare, ["# "]) {
                    guard out["title"] == nil else { throw CLIError.usage("Line \(i + 1): one project at a time, so only one # title.") }
                    out["title"] = .string(title)
                } else if let h = after(bare, ["## ", "### "]) { heading = h.isEmpty ? nil : h } else if let title = after(bare, bullets) {
                    if isDone(bare) { throw CLIError.usage("Line \(i + 1) is done already. Leave it out.") }
                    todos.append(["title": .string(title)])
                    todos[todos.count - 1]["heading"] = heading.map(Value.string)
                } else {
                    guard todos.isEmpty, heading == nil, out["title"] != nil else { throw CLIError.usage("Line \(i + 1) isn't a to-do (- …), a heading (## …) or part of one (indented).") }
                    if let when = after(bare, ["when: "]) { out["when"] = .string(when) } else if let due = after(bare, ["due: ", "deadline: "]) { out["deadline"] = .string(due) } else {
                        notes += (notes.isEmpty ? [] : [space]) + [String(bare)]
                    }
                }
                continue
            }
            guard var t = todos.popLast() else { throw CLIError.usage("Line \(i + 1) is indented, with no to-do above it.") }
            func add(_ key: String, _ v: [String]) {
                let had: [Value] = if case .array(let a)? = t[key] { a } else { [] }
                t[key] = .array(had + v.map(Value.string))
            }
            if isDone(bare) { throw CLIError.usage("Line \(i + 1) is done already. Leave it out.") }
            if let step = after(bare, bullets) { add("checklist", [step]) } else if let when = after(bare, ["when: "]) { t["when"] = .string(when) } else if let due = after(bare, ["due: ", "deadline: "]) {
                t["deadline"] = .string(due)
            } else if let rule = after(bare, ["repeat: "]) { t["repeat"] = .string(rule) } else if let tags = after(bare, ["tags: "]) { add("tags", tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }) } else {
                t["notes"] = .string((t["notes"]?.string.map { $0 + space } ?? "") + bare)
            }
            todos.append(t)
        }
        if !notes.isEmpty { out["notes"] = .string(notes.joined()) }
        out["todos"] = .array(todos.map(Value.object))
        return out
    }

    public static func json(_ text: String) throws -> Fields {
        guard case .object(let f)? = try? JSONDecoder().decode(Value.self, from: Data(text.utf8)) else { throw CLIError.usage("That isn't a JSON object.") }
        return f
    }
}

/// A tool's answer as an outline, which is shorter than JSON and as easy to read.
public enum Outline {
    public static func text(_ value: Value) -> String { lines(value, "").joined(separator: "\n") }

    private static func lines(_ value: Value, _ indent: String) -> [String] {
        guard case .object(let f) = value else { return ["\(indent)\(word(value) ?? "")"] }
        return f.keys.sorted().flatMap { key -> [String] in
            let v = f[key]!
            if let w = word(v) {
                let parts = w.split(separator: "\n", omittingEmptySubsequences: false)
                return parts.count < 2 ? ["\(indent)\(key): \(w)"] : ["\(indent)\(key):"] + parts.map { "\(indent)  \($0)" }
            }
            guard case .array(let items) = v else { return ["\(indent)\(key):"] + lines(v, indent + "  ") }
            if items.isEmpty { return ["\(indent)\(key): none"] }
            return ["\(indent)\(key):"] + items.flatMap { item -> [String] in
                if let w = word(item) { return ["\(indent)- \(w)"] }
                // One line for a row; its parts on lines of their own if any has parts itself.
                if case .object(let o) = item, let row = row(o) { return ["\(indent)- \(row)"] }
                var inner = lines(item, indent + "  ")
                if let first = inner.first { inner[0] = "\(indent)- " + first.dropFirst(indent.count + 2) }
                return inner
            }
        }
    }

    private static func row(_ o: Fields) -> String? {
        var o = o, said: [String] = []
        for key in ["id", "title"] { if let w = o[key].flatMap(word) { said.append(w); o[key] = nil } }
        for key in o.keys.sorted() {
            guard let w = word(o[key]!), !w.contains("\n") else { return nil }
            said.append("\(key): \(w)")
        }
        return said.joined(separator: " | ")
    }

    private static func word(_ v: Value) -> String? {
        switch v {
        case .null: "none"
        case .bool(let b): b ? "yes" : "no"
        case .int(let i): String(i)
        case .string(let s): s
        case .array(let a) where !a.isEmpty && a.allSatisfy({ $0.string != nil && $0.string!.count < 60 && !$0.string!.contains("\n") }): a.compactMap(\.string).joined(separator: ", ")
        default: nil
        }
    }
}
