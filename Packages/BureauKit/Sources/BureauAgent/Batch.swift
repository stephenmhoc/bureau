import BureauCore
import BureauKit
import Foundation

/// Ids for things made together, each after the one before even within a millisecond: what has no sort key is shown in the
/// order of its id, and agents can't give one a key.
struct OrderedIDs {
    private var millis: UInt64, count: UInt16 = 0
    private var random = SystemRandomNumberGenerator()

    init(now: Date) { millis = UInt64(max(0, now.timeIntervalSince1970 * 1000)) }

    mutating func next() -> UUID {
        var b = UUID.v7(milliseconds: millis, using: &random).uuid
        // The 12 bits after the time, which RFC 9562 leaves for a counter.
        (b.6, b.7) = (0x70 | UInt8(count >> 8), UInt8(truncatingIfNeeded: count))
        count += 1
        if count == 4096 { (millis, count) = (millis + 1, 0) }
        return UUID(uuid: b)
    }

    /// When an id was made.
    static func date(_ id: UUID) -> Date {
        let b = id.uuid
        return Date(timeIntervalSince1970: Double([b.0, b.1, b.2, b.3, b.4, b.5].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }) / 1000)
    }
}

extension AgentTools {
    private static let mostTodos = 200, mostDocuments = 20

    /// A to-do to be made, as it was asked for.
    private struct Planned { var fields: Fields, heading: String? }

    private func planned(_ a: Arguments) throws -> [Planned] {
        let all = try a.objects("todos")
        guard all.count <= Self.mostTodos else { throw ToolFailure("That's \(all.count) to-dos; at most \(Self.mostTodos) go in one call. Nothing was added.") }
        return try all.enumerated().map { i, t in
            do {
                let heading = try t.string("heading")?.trimmingCharacters(in: .whitespacesAndNewlines)
                return Planned(fields: try todoFields(t, new: true).merging(["state": "open"]) { $1 }, heading: heading?.isEmpty == false ? heading : nil)
            } catch let e as ToolFailure { throw ToolFailure("To-do \(i + 1): \(e.message) Nothing was added.") }
        }
    }

    func addTodos(_ a: Arguments) async throws -> Value {
        let todos = try planned(a), place = try place(a, .todo)
        guard !todos.isEmpty else { throw ToolFailure("todos is empty.") }
        let project = place["project"]?.string.flatMap(UUID.init(uuidString:))
        if project == nil, todos.contains(where: { $0.heading != nil }) { throw ToolFailure("Only a project has headings. Give a project as the list, or use add_project for a new one. Nothing was added.") }
        return try await add(todos, in: place, project: project)
    }

    func addProject(_ a: Arguments) async throws -> Value {
        var f: Fields = ["title": .string(try a.line("title")), "status": "open"]
        if let notes = try a.string("notes"), !notes.isEmpty { f["notes"] = .string(try linked(notes)) }
        f.merge(try dates(a, new: true)) { $1 }
        if let name = try a.string("area"), !name.allSatisfy(\.isWhitespace) {
            guard case .area(let area) = try target(name, builtins: false) else { throw ToolFailure("area must be an area, and that's a project. Leave it out for none.") }
            f["area"] = .ref(area.id)
        } else if let scope = link.me?.scope, !scope.everything, !scope.unfiled {
            let mine = library.snapshot.areas.filter { scope.areas.contains($0.id) }
            if mine.count > 1 { throw ToolFailure("This agent has several areas, so say which it goes in: \(mine.prefix(20).map(\.title).joined(separator: "; ")). Nothing was added.") }
            guard let area = mine.first?.id ?? scope.areas.min(by: { $0.uuidString < $1.uuidString }) else {
                throw ToolFailure("This agent only has some projects, and can't add another. Add to one of those with add_todos.")
            }
            f["area"] = .ref(area)
        }
        let todos = try planned(a), documents = try a.objects("documents")
        guard documents.count <= Self.mostDocuments else { throw ToolFailure("At most \(Self.mostDocuments) documents go in one call. Nothing was added.") }
        if !documents.isEmpty, link.me?.permissions.contains(.writeNotes) != true { throw ToolFailure("This agent may not write notes, so leave documents out. Nothing was added.") }
        let notes = try documents.map { ["title": .string(try $0.line("title")), Schema.body: .string(try linked(try $0.required("body"))), "kind": "note"] as Fields }
        return try await add(todos, in: [:], project: nil, new: f, documents: notes)
    }

    /// Long enough for a client to give up on an answer and try again, and too short for the owner to want the same twice.
    private static let retried: TimeInterval = 600

    /// Makes to-dos, and what holds them, in one go. What an earlier try made is left as it is and only the rest added.
    private func add(_ todos: [Planned], in place: Fields, project: UUID?, new: Fields? = nil, documents: [Fields] = []) async throws -> Value {
        // Asked now, not remembered: whether there's room is decided before anything is made.
        let me = try await link.identify(), s = library.snapshot, now = library.now()
        for f in [new ?? [:]] + todos.map(\.fields) + documents {
            if let long = f.keys.sorted().first(where: { (f[$0]?.string?.utf8.count ?? 0) > AgentLimits.maxTextBytes }) {
                throw ToolFailure("One \(long) is too long: agents can write at most \(AgentLimits.maxTextBytes >> 10) KB. Nothing was added.")
            }
        }
        func isRetried(_ by: Actor, _ id: UUID) -> Bool { by.agentName == me.name && now.timeIntervalSince(OrderedIDs.date(id)) < Self.retried }

        var ids = OrderedIDs(now: now), changes: [(kind: Op.Kind, ref: RecordRef)] = [], there = 0
        var project = project, place = place
        let area = new?["area"]?.string.flatMap(UUID.init(uuidString:))
        if let new, let other = s.projects.first(where: { $0.isOpen && Self.same($0.title, new["title"]?.string ?? "") && $0.area == area && !isRetried($0.createdBy, $0.id) }) {
            throw ToolFailure("There's an open project with that name already (\(ShortID.of(other.id)), by \(who(other.createdBy))). Look at it with list, and add what's missing with add_todos. Nothing was added.")
        }
        if let new {
            if let had = s.projects.last(where: { isRetried($0.createdBy, $0.id) && $0.isOpen && Self.same($0.title, new["title"]?.string ?? "") && $0.area == area }) {
                (project, there) = (had.id, 1)
            } else {
                let id = ids.next()
                changes.append((.create(new), RecordRef(.project, id)))
                project = id
            }
            place = ["project": .ref(project!)]
        }

        // Headings first, in the order they come up, so they stand in that order.
        var headings: [String: UUID] = [:]
        for h in s.headings where h.project == project && !h.archived { headings[h.title.lowercased()] = headings[h.title.lowercased()] ?? h.id }
        for case let name? in todos.map(\.heading) where headings[name.lowercased()] == nil {
            let id = ids.next()
            headings[name.lowercased()] = id
            changes.append((.create(["title": .string(name), "project": .ref(project!)]), RecordRef(.heading, id)))
        }

        // In a list that was there, what's open in it already counts too, whoever added it.
        var had = s.todos.filter { isRetried($0.createdBy, $0.id) || new == nil && $0.isOpen }
        let made: [UUID] = todos.map { t in
            var f = t.fields.merging(place) { $1 }
            let heading = t.heading.flatMap { headings[$0.lowercased()] }
            f["heading"] = heading.map(Value.ref)
            if let i = had.firstIndex(where: { h in
                Self.same(h.title, f["title"]?.string ?? "") && s.projectID(of: h) == project && h.heading == heading && (project != nil || h.area == f["area"]?.string.flatMap(UUID.init(uuidString:)))
                    && SameTodo.adds(f, to: (try? link.store.record(h.ref))?.fields ?? [:]).isEmpty
            }) {
                there += 1
                return had.remove(at: i).id
            }
            let id = ids.next()
            changes.append((.create(f), RecordRef(.todo, id)))
            return id
        }
        var hadNotes = s.notes.filter { isRetried($0.createdBy, $0.id) && $0.project == project }
        for d in documents {
            if let i = hadNotes.firstIndex(where: { Self.same($0.title, d["title"]?.string ?? "") }) { hadNotes.remove(at: i); there += 1; continue }
            changes.append((.create(d.merging(place) { $1 }), RecordRef(.note, ids.next())))
        }

        let notes = changes.count { $0.ref.type == .note }
        try checkRoom(me, .suggestions, changes.count - notes)
        try checkRoom(me, .notes, notes)

        // The project goes first: refused, it would leave everything else in no place at all.
        var results: [OpResult] = []
        if changes.first?.ref.type == .project {
            results = try await link.send([changes[0]])
            switch results[0] {
            case .rejected("duplicate", _): throw ToolFailure("You added this project a few minutes ago, and it has been finished or deleted since. Nothing was added. Ask the owner before you add it again.")
            case .rejected(let code, let reason): throw await refused(code, reason)
            default: break
            }
        }
        if results.count < changes.count { results += try await link.send(Array(changes.dropFirst(results.count))) }
        var added: [RecordType: Int] = [:], missing: [Value] = [], first: [UUID: UUID] = [:]
        for (change, result) in zip(changes, results) {
            guard case .rejected(let code, let reason) = result else {
                added[change.ref.type, default: 0] += 1
                link.count(change.ref.type == .note ? .notes : .suggestions)
                continue
            }
            if code == "duplicate", let id = reason.split(separator: " ").last.flatMap({ UUID(uuidString: String($0)) }) {
                (first[change.ref.id], there) = (id, there + 1)
                continue
            }
            let failure = await refused(code, reason)
            if case .create(let f) = change.kind { missing.append(.object(["title": f["title"] ?? "", "why": .string(failure.message)])) }
        }
        try? await link.refresh()

        var out: Fields = ["done": .bool(missing.isEmpty)]
        let gone = Set(zip(changes, results).filter { if case .rejected = $0.1 { true } else { false } }.map(\.0.ref.id))
        out["todos"] = .array(made.map { first[$0] ?? $0 }.filter { !gone.contains($0) }.map(short))
        if new != nil, let project { (out["id"], out["link"]) = (short(project), .string(RecordLink.url(project))) }
        out["added"] = .object(Dictionary(uniqueKeysWithValues: added.map { ([.project: "projects", .heading: "headings", .todo: "todos"][$0.key] ?? "notes", .int(Int64($0.value))) }))
        if there > 0 { (out["there_already"], out["message"]) = (.int(Int64(there)), "What was there already was left as it is, and only the rest was added.") }
        if !missing.isEmpty { (out["not_added"], out["message"]) = (.array(missing), "Some of it wasn't added. Tell the owner which.") }
        return .object(out.merging(await left(.suggestions)) { $1 })
    }

    func checkRoom(_ me: AgentSelf, _ kind: AgentLimits.Kind, _ count: Int) throws {
        guard count > 0, let limits = me.limits, let today = me.today else { return }
        let left = max(0, limits[kind] - today[kind])
        guard count > left else { return }
        let what = name(of: kind)
        throw ToolFailure("That needs \(count) \(what), and this agent may make \(left) more today. Nothing was \(kind == .changes ? "changed" : "added"). "
                          + (left == 0 ? "The count starts again at the owner's midnight. Tell the owner." : "Do the part that fits and tell the owner what's left out, or wait until after their midnight."))
    }
}
