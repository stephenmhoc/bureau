import BureauCore
import BureauKit
import Foundation

extension AgentTools {
    // MARK: Fields

    func dates(_ a: Arguments, new: Bool) throws -> Fields {
        var f: Fields = [:]
        for name in ["when", "deadline"] {
            guard let text = try a.string(name)?.trimmingCharacters(in: .whitespaces) else { continue }
            if text.isEmpty { if !new { f[name] = .null }; continue }
            if name == "when", ["anytime", "someday"].contains(text.lowercased()) { if !new { f[name] = .null }; continue }
            guard let p = WhenParser.parse(text, today: library.today, calendar: library.calendar), !p.evening, p.reminder == nil else {
                throw ToolFailure("\(name) must be a day, such as tomorrow or 2027-01-05, with no time.")
            }
            switch p.when {
            case .day(let d): f[name] = .string(d.description)
            }
        }
        return f
    }

    private func priority(_ a: Arguments) throws -> Value? {
        guard let text = try a.string("priority")?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        if text.isEmpty || text == "none" { return .null }
        guard let priority = Priority(rawValue: text) else { throw ToolFailure("priority must be high, medium, low or none.") }
        return .string(priority.rawValue)
    }

    /// How it repeats, as the apps' own field reads it. Like there, one with no day starts today.
    private func repeats(_ a: Arguments, of t: Todo?, _ f: inout Fields) throws {
        guard let text = try a.string("repeat")?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        guard !text.isEmpty else { if t != nil { f["repeat"] = .null }; return }
        guard var rule = RepeatRule.parse(text), Schema.checkRepeat(rule.value) == nil else {
            throw ToolFailure("Couldn't read repeat. Say it like: every weekday, every 2 weeks on mon, monthly on the last day, every 2nd tuesday, 3 days after completion, or weekly 5 times.")
        }
        guard rule.reminder == nil else { throw ToolFailure("Leave the time out of repeat: only the owner sets when they're reminded.") }
        if let old = t?.rule, old.summary == rule.summary { f["repeat"] = t?.repeatRule } else {
            // The time the owner wants to be reminded at stays theirs.
            rule.reminder = t?.rule?.reminder
            f["repeat"] = rule.value
        }
        switch f["when"] {
        case nil: if t?.when == nil { f["when"] = .string(library.today.description) }
        case .string(let s)? where Day(s) != nil: break
        default: throw ToolFailure("A to-do that repeats needs a day for its first time: give when as a day, or leave it out to start today.")
        }
    }

    /// As they're written already, where there's one that differs only in its capitals.
    private func tags(_ a: Arguments) throws -> Value? {
        guard let words = try a.strings("tags") else { return nil }
        let known = library.allTags
        var out: [String] = []
        for w in words.map({ $0.hasPrefix("@") ? String($0.dropFirst()) : $0 }) where !w.isEmpty && !out.contains(where: { Self.same($0, w) }) {
            out.append(known.first { Self.same($0, w) } ?? w)
        }
        return .array(out.map(Value.string))
    }

    func todoFields(_ a: Arguments, new: Bool, of t: Todo? = nil) throws -> Fields {
        var f = try dates(a, new: new)
        try repeats(a, of: t, &f)
        if new || a.has("title") { f["title"] = .string(try a.line("title")) }
        if let notes = try a.string("notes"), !(new && notes.isEmpty) { f["notes"] = notes.isEmpty ? .null : .string(try linked(notes)) }
        f["tags"] = try tags(a)
        f["priority"] = try priority(a)
        if new, f["priority"]?.isNull == true { f["priority"] = nil }
        // No ids, so that the same to-do sent again is seen to be the same.
        if new, let steps = try a.strings("checklist"), !steps.isEmpty { f["checklist"] = .array(steps.map { .object(["title": .string($0), "done": false]) }) }
        return f
    }

    // MARK: What came of it

    /// What the server refused, for the model. Its reasons are fixed words, never content.
    func refused(_ code: String, _ reason: String) async -> ToolFailure {
        switch code {
        case "not_found": ToolFailure("Not found, or outside the lists this agent may use. Look it up again with find or list.")
        case "agent_paused": ToolFailure("The owner has paused this agent. Stop, and don't retry.")
        case "limit_reached": ToolFailure(await overLimit(AgentLimits.Kind.allCases.first { reason.hasSuffix(" " + $0.rawValue) } ?? .suggestions))
        case "forbidden": ToolFailure("The owner doesn't let this agent do that (\(reason)). Don't retry; if it matters, tell the owner.")
        default: ToolFailure("Bureau refused that: \(reason).")
        }
    }

    func name(of kind: AgentLimits.Kind) -> String {
        switch kind {
        case .suggestions: "new to-dos, projects and headings"
        case .needsYou: "questions and flags"
        case .notes: "new notes and journal entries"
        case .changes: "changes to what isn't its own"
        }
    }

    private func overLimit(_ kind: AgentLimits.Kind) async -> String {
        let me = try? await link.identify(), what = name(of: kind)
        let used = me?.limits.map { $0[kind] == 0 ? "The owner lets this agent make no \(what)." : "This agent has made all \($0[kind]) of the \(what) it may make today." }
        return (used ?? "Today's limit on \(what) is reached.")
            + (me?.limits?[kind] == 0 ? " Don't retry." : " The count starts again at midnight (\(me?.timeZone ?? "UTC")). Don't retry today, and don't add it another way.")
    }

    /// How many more it may make today, for the answer to one that worked.
    func left(_ kind: AgentLimits.Kind) async -> Fields {
        guard let me = try? await link.identity(), let limits = me.limits, let today = me.today else { return [:] }
        return ["left_today": .int(Int64(max(0, limits[kind] - today[kind])))]
    }

    /// Reads back what a write made. A key that can't read what it wrote still gets its id.
    func after(_ ref: RecordRef, _ extra: Fields = [:]) async throws -> Value {
        // The change is made: a failure to read it back mustn't look like one to make it.
        do { try await link.refresh() } catch {
            return .object(["id": .ref(ref.id), "done": true].merging(extra) { $1 })
        }
        var out: Fields = ["id": .ref(ref.id)]
        if ref.type == .todo, let t = library.snapshot.todo(ref.id), case .object(let f) = todoValue(t) { out = f }
        if ref.type == .note, let n = library.snapshot.note(ref.id), case .object(let f) = noteValue(n, body: false) { out = f }
        out["done"] = true
        return .object(out.merging(extra) { $1 })
    }

    private func set(_ f: Fields, on ref: RecordRef) async throws {
        if case .rejected(let code, let reason) = try await link.send(.set(f), on: ref) { throw await refused(code, reason) }
    }

    // MARK: To-dos

    enum Start { case open, needsYou }

    func addTodo(_ a: Arguments, _ start: Start) async throws -> Value {
        var f = try todoFields(a, new: true)
        f.merge(try place(a, .todo)) { $1 }
        if let name = try a.string("heading"), !name.allSatisfy(\.isWhitespace) {
            f["heading"] = .ref(try heading(name, in: f["project"]?.string.flatMap(UUID.init(uuidString:))))
        }
        if let had = alreadyThere(f, start) { return had }
        f["state"] = "open"
        if start == .needsYou { f["needsYou"] = true }
        return try await create(f, .todo, counted: start == .needsYou ? .needsYou : .suggestions)
    }

    /// The same to-do, whoever added it: another agent, the owner, or this one in another conversation.
    private func alreadyThere(_ f: Fields, _ start: Start) -> Value? {
        let s = library.snapshot, title = f["title"]?.string ?? "", list = f["project"]?.string ?? f["area"]?.string
        let same = s.todos.filter { t in
            let place = s.projectID(of: t) ?? t.area
            return Self.same(t.title, title) && (list == nil || place == nil || list == place?.uuidString.lowercased() || list == place?.uuidString)
        }
        // Flagging what's there already still tells the owner, unless they've been told.
        if let t = same.first(where: { ($0.isOpen || $0.state == .suggested) && (start != .needsYou || $0.needsYou) }) {
            let more = SameTodo.adds(f, to: (try? link.store.record(t.ref))?.fields ?? [:])
            guard more.isEmpty else {
                return .object(["id": short(t.id), "title": .string(t.title), "done": false, "message": .string("There's an open to-do called that already, added by \(t.agentName == link.me?.name ? "you" : who(t.createdBy)), with other \(more.joined(separator: ", ")). Nothing was added. If it's the same thing, change that one or leave it. If it isn't, add yours under a title that tells them apart.")])
            }
            return .object(["id": short(t.id), "title": .string(t.title), "done": true, "duplicate": true, "message": .string("It was there already, added by \(t.agentName == link.me?.name ? "you" : who(t.createdBy)). Nothing was added.")])
        }
        return nil
    }

    private func create(_ f: Fields, _ type: RecordType, counted: AgentLimits.Kind) async throws -> Value {
        let (id, isNew) = try await make(f, type, counted: counted)
        if isNew { return try await after(RecordRef(type, id), left(counted)) }
        try? await link.refresh()
        let by = try link.store.record(RecordRef(type, id))?.createdBy
        return try await after(RecordRef(type, id), ["duplicate": true, "message": .string(by.map { $0.agentName == link.me?.name } ?? true
            ? "You added this a moment ago; nothing was added again." : "It was there already, added by \(by.map(who) ?? "another") a moment ago. Nothing was added.")])
    }

    /// Makes one thing, or finds the one that the same words made a moment ago.
    private func make(_ f: Fields, _ type: RecordType, counted: AgentLimits.Kind) async throws -> (id: UUID, isNew: Bool) {
        let ref = RecordRef(type, .v7())
        switch try await link.send(.create(f), on: ref) {
        case .rejected("duplicate", let reason):
            guard let first = reason.split(separator: " ").last.flatMap({ UUID(uuidString: String($0)) }) else { throw await refused("duplicate", reason) }
            return (first, false)
        case .rejected(let code, let reason): throw await refused(code, reason)
        default:
            link.count(counted)
            return (ref.id, true)
        }
    }

    /// A to-do this agent may work on, still open.
    private func own(_ a: Arguments, open: Bool = true) throws -> Todo {
        let t = try todo(a), me = link.me?.name
        if let other = t.assignee, other != me, t.agentName == me { throw ToolFailure("The owner gave that to-do to \(other). Leave it to them.") }
        guard t.assignee == me || t.agentName == me else { throw ToolFailure("Only for to-dos you made or were given. The owner has to give you this one first.") }
        guard !open || t.isOpen || t.state == .suggested && t.agentName == me else { throw ToolFailure("That to-do is \(t.state.rawValue) already. If there's more to do, ask the owner to send it back.") }
        return t
    }

    /// A to-do, if this agent may do that to it. The server says so too, and knows better what I've changed since it was made.
    private func todo(_ a: Arguments, for action: Permission.Action) throws -> Todo {
        let t = try todo(a)
        guard let p = link.me?.policy else { return t }
        var owner = p.owner(of: ["assignee": t.assignee.map(Value.string) ?? .null], createdBy: t.createdBy)
        if owner == .own, t.assignee.map({ $0 != p.name }) ?? false { owner = .others }
        guard p.may(action, .todos, owner) else { throw ToolFailure("The owner doesn't let this agent \(action.rawValue) \(Self.whose(owner)) to-dos. Leave it, and tell them if it matters.") }
        return t
    }

    private func editable(_ a: Arguments) throws -> Todo {
        let t = try todo(a, for: .update)
        guard ![.canceled, .dismissed].contains(t.state) else { throw ToolFailure("The owner has dropped that to-do.") }
        return t
    }

    private func finishable(_ a: Arguments) throws -> Todo {
        let t = try todo(a, for: .complete)
        guard t.state != .suggested || isMine(t) else { throw ToolFailure("The owner hasn't accepted that suggestion yet, so there's nothing to finish.") }
        return t
    }

    func deleteTodo(_ a: Arguments) async throws -> Value {
        let t = try todo(a), me = link.me?.name
        // Being given one doesn't make it this agent's to delete.
        if t.assignee != me { _ = try todo(a, for: .delete) }
        let isIts = t.agentName == me && t.assignee.map { $0 == me } ?? true
        if case .rejected(let code, let reason) = try await link.send(.delete, on: t.ref) { throw await refused(code, reason) }
        return try await deleted(t.ref, t.title, isMine: isIts)
    }

    private func deleted(_ ref: RecordRef, _ title: String, isMine: Bool) async throws -> Value {
        let done: Value = .object(["id": short(ref.id), "title": .string(title), "done": true, "message": "Deleted. The owner can put it back from the Trash."])
        if !isMine { link.count(.changes) }
        try? await link.refresh()
        return done
    }

    private func isMine(_ t: Todo) -> Bool { link.me.map { t.agentName == $0.name || t.assignee == $0.name } ?? false }

    /// The day of a reminder is its own, and only the owner's devices move it along.
    private func checkReminder(_ t: Todo, _ f: Fields) throws {
        if f["when"] != nil, f["when"] != t.whenValue, t.reminder != nil { throw ToolFailure("It has a reminder, so only the owner can change its day.") }
    }

    /// Focus is the first part of Today, so what's in it has to be there, and what leaves Today leaves it.
    private func focus(_ a: Arguments, _ t: Todo, _ f: inout Fields) throws {
        func day(_ key: String, _ was: Day?) -> Day? { f[key].map { $0.string.flatMap(Day.init) } ?? was }
        let isToday = t.needsMe || [day("when", t.when), day("deadline", t.deadline)].contains { $0.map { $0 <= library.today } ?? false }
        if let given = a.fields["focus"], !given.isNull {
            guard let on = given.bool else { throw ToolFailure("focus must be true or false.") }
            guard !on || t.isOpen else { throw ToolFailure("Only an open to-do can be in Focus.") }
            guard !on || isToday else { throw ToolFailure("Focus is the first part of Today, and that to-do isn't in Today. Give when: today with it.") }
            if on != t.focus { f["focus"] = .bool(on) }
        } else if t.focus, !isToday, link.me?.policy.may(.update, .todos, .yours) == true { f["focus"] = false }
    }

    func updateTodo(_ a: Arguments) async throws -> Value {
        let t = try editable(a)
        var f = try todoFields(a, new: false, of: t)
        if a.has("checklist") {
            var had = t.checklist
            f["checklist"] = .array(try a.objects("checklist").map { step in
                let title = try step.line("title")
                let i = had.firstIndex { Self.same($0.title, title) }, old = i.map { had.remove(at: $0) }
                return .object(["id": .ref(old?.id ?? .v7()), "title": .string(title), "done": .bool(step.fields["done"]?.bool ?? old?.done ?? false)])
            })
        }
        try focus(a, t, &f)
        guard !f.isEmpty || a.has("focus") else { throw ToolFailure("Give at least one field to change.") }
        // In Focus already, or not in it.
        if f.isEmpty { return try await after(t.ref) }
        try checkReminder(t, f)
        try await set(f, on: t.ref)
        if !isMine(t) || f["focus"] != nil { link.count(.changes) }
        return try await after(t.ref)
    }

    func startTodo(_ a: Arguments) async throws -> Value {
        let t = try own(a), progress = try a.required("progress").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard progress.utf8.count <= AccessCheck.maxProgressBytes else { throw ToolFailure("progress is one short line, at most \(AccessCheck.maxProgressBytes) characters. Longer findings go in finish_todo's note.") }
        guard t.isOpen else { throw ToolFailure("The owner hasn't accepted that suggestion yet, so there's nothing to start.") }
        // The same agent may be at it in two conversations. Then the first is left to it, with its own line in place. A command
        // without a conversation has a session to itself, which says nothing, and neither do two that both came over the web:
        // the server names those sessions, and nothing tells one conversation there from another.
        if !isAnswered(t), let before = t.progress, let at = progressDate(t), library.now().timeIntervalSince(at) < 1800, a.fields["take_over"]?.bool != true,
           case .agent(let name, let session)? = try link.store.record(t.ref)?.updatedBy, name == link.me?.name, session != link.session,
           ![session, link.session].contains(where: { $0.hasPrefix("cli-") }), !(session.hasPrefix("default-") && link.session == "default") {
            return .object(["id": short(t.id), "done": false, "progress": .string(before), "progress_at": .string(local(at)),
                            "message": "Another conversation of yours was at this less than half an hour ago, so it was left as it is. If that has stopped, call this again with take_over."])
        }
        // The reply stays: whoever goes on with this in another conversation needs it as much. The next question replaces it.
        try await set(["progress": .string(progress)], on: t.ref)
        var said: Fields = [:]
        if let before = t.progress, let at = progressDate(t) { said["started_before"] = .object(["progress": .string(before), "at": .string(local(at))]) }
        return try await after(t.ref, said)
    }

    func ask(_ a: Arguments) async throws -> Value {
        let t = try own(a), question = try linked(a.required("question")).trimmingCharacters(in: .whitespacesAndNewlines)
        guard question.utf8.count <= AccessCheck.maxQuestionBytes else { throw ToolFailure("That question is too long. Ask it in a few lines, and put the rest in a note.") }
        guard t.isOpen else { throw ToolFailure("The owner hasn't accepted that suggestion yet, so there's nothing to ask about.") }
        // Once is enough: a second would notify them again.
        if let asked = t.question, t.reply == nil {
            return .object(["id": short(t.id), "done": false, "your_question": .string(asked), "message": "Your question is still waiting for the owner, so this one wasn't sent. Do what you can without an answer, or stop here."])
        }
        try await set(["question": .string(question), "needsYou": true, "reply": .null], on: t.ref)
        if !t.needsYou { link.count(.needsYou) }
        var said = await left(.needsYou)
        said["reply_before"] = t.reply.map(Value.string)
        return try await after(t.ref, said.merging([
            "message": "The owner has been asked. Do what doesn't depend on the answer, then stop and say what you're waiting for. The answer will be in catch_up.",
        ]) { $1 })
    }

    func finishTodo(_ a: Arguments) async throws -> Value {
        let t = try finishable(a), written = try a.object("note")
        if a.has("note"), a.has("note_id") { throw ToolFailure("Give note or note_id, not both.") }
        guard t.isOpen || t.state == .completed || t.state == .suggested else { throw ToolFailure("That to-do was \(t.state.rawValue) by the owner. Leave it.") }
        if t.state == .completed, t.result != nil || written == nil && !a.has("note_id") { return .object(["id": short(t.id), "done": true, "message": "It was already done."]) }
        // The server makes the next one. Asked here first, so that no note is written for one it won't complete.
        if t.isRepeating, t.state == .suggested { throw ToolFailure("The owner hasn't accepted that suggestion yet, and it repeats, so it can't be finished. Leave it.") }
        if t.isRepeating, t.isOpen, let state = try link.store.record(t.ref) {
            do throws(OpError) { _ = try NextCopy.onServer(state, link.me?.timeZone.flatMap(TimeZone.init(identifier:)), library.now()) } catch {
                guard case .forbidden(let why) = error else { throw error }
                throw ToolFailure("Not finished: \(why). Say how it stands with start_todo, and leave it.")
            }
        }

        var result = a.has("note_id") ? try note(a, "note_id").id : nil
        if let written {
            guard link.me?.policy.may(.create, .notes) == true else { throw ToolFailure("This agent may not write notes. Finish it without one, and tell the owner what you found.") }
            var f: Fields = ["title": .string(try written.line("title")), Schema.body: .string(try linked(written.required("body"))), "kind": "note"]
            if let p = library.snapshot.projectID(of: t) { f["project"] = .ref(p) } else if let area = t.area { f["area"] = .ref(area) }
            result = try await make(f, .note, counted: .notes).id
        }
        var f: Fields = ["state": "completed"]
        f["result"] = result.map(Value.ref)
        // Nobody needs to answer it any more.
        if t.question != nil, t.reply == nil { f.merge(["question": .null, "needsYou": false]) { $1 } }
        do { try await set(f, on: t.ref) } catch let e as ToolFailure {
            guard written != nil, let result else { throw e }
            throw ToolFailure("The note was written (\(ShortID.of(result))), but the to-do wasn't finished: \(e.message)")
        }
        if !isMine(t) { link.count(.changes) }
        let answer = try await after(t.ref)
        guard t.isRepeating, case .object(var out) = answer, let next = NextCopy.id(of: t).flatMap(library.snapshot.todo), next.isOpen else { return answer }
        out["next"] = .object(["id": short(next.id), "when": next.when.map { .string($0.description) } ?? .null])
        return .object(out)
    }

    // MARK: Tidying

    func tidy(_ a: Arguments) async throws -> Value {
        let items = try a.objects("changes")
        guard !items.isEmpty, items.count <= 200 else { throw ToolFailure(items.isEmpty ? "changes is empty." : "At most 200 to-dos go in one call. Nothing was changed.") }
        var seen: Set<UUID> = []
        let asked: [(kind: Op.Kind, ref: RecordRef)] = try items.enumerated().map { i, item in
            do {
                let t = try todo(item, for: .update)
                guard seen.insert(t.id).inserted else { throw ToolFailure("It's there twice. Put all its changes in one.") }
                return (.set(try tidied(t, item)), t.ref)
            } catch let e as ToolFailure { throw ToolFailure("Change \(i + 1): \(e.message) Nothing was changed.") }
        }
        // One that's in Focus already, say, is as it should be.
        let changes = asked.filter { $0.kind != .set([:]) }
        let me = try await link.identity()
        func counts(_ change: (kind: Op.Kind, ref: RecordRef)) -> Bool {
            if case .set(let f) = change.kind, f["focus"] != nil { return true }
            return !(library.snapshot.todo(change.ref.id).map(isMine) ?? false)
        }
        try checkRoom(me, .changes, changes.count(where: counts))
        var failed: [Value] = []
        for (change, result) in zip(changes, try await link.send(changes)) {
            guard case .rejected(let code, let reason) = result else {
                if counts(change) { link.count(.changes) }
                continue
            }
            failed.append(.object(["id": short(change.ref.id), "why": .string(await refused(code, reason).message)]))
        }
        try? await link.refresh()
        var out: Fields = ["done": .bool(failed.isEmpty), "changed": .int(Int64(changes.count - failed.count))]
        if !failed.isEmpty { (out["not_changed"], out["message"]) = (.array(failed), "The rest was changed. Send only these again, if at all.") }
        return .object(out)
    }

    /// The fields that change, as the apps change them (`Library.move` and `setWhen`).
    private func tidied(_ t: Todo, _ a: Arguments) throws -> Fields {
        guard t.isOpen else { throw ToolFailure("That to-do isn't open.") }
        var f = try dates(a, new: false), project = library.snapshot.projectID(of: t)
        f["tags"] = try tags(a)
        f["priority"] = try priority(a)
        try repeats(a, of: t, &f)
        if let name = try a.string("list")?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            if name.lowercased() == "inbox" {
                f.merge(["area": .null, "project": .null, "heading": .null]) { $1 }
                project = nil
            } else {
                switch try target(name, builtins: false) {
                case .area(let area):
                    f.merge(["area": .ref(area.id), "project": .null, "heading": .null]) { $1 }
                    project = nil
                case .project(let p):
                    guard p.isOpen else { throw ToolFailure("That project is finished.") }
                    f.merge(["area": .null, "project": .ref(p.id)]) { $1 }
                    if p.id != project { f["heading"] = .null }
                    project = p.id
                case .builtin, .folder: break
                }
            }
        }
        if let name = try a.string("heading") { f["heading"] = name.allSatisfy(\.isWhitespace) ? .null : .ref(try heading(name, in: project)) }
        try focus(a, t, &f)
        guard !f.isEmpty || a.has("focus") else { throw ToolFailure("It says nothing to change.") }
        try checkReminder(t, f)
        return f
    }

    // MARK: Notes

    func writeNote(_ a: Arguments, _ kind: NoteKind) async throws -> Value {
        var f: Fields = ["title": .string(try a.line("title")), Schema.body: .string(try linked(try a.required("body"))), "kind": .string(kind.rawValue)]
        if kind == .note { f.merge(try place(a, .note)) { $1 } }
        return try await create(f, .note, counted: .notes)
    }

    func editNote(_ a: Arguments) async throws -> Value {
        let n = try note(a)
        guard let base = a.fields["base_seq"].flatMap({ $0.int ?? $0.string.flatMap(Int64.init) }), base >= 0 else { throw ToolFailure("base_seq must be the seq read_note gave.") }
        let items = try a.objects("edits")
        guard !items.isEmpty else { throw ToolFailure("edits must be a list of {old_text, new_text}.") }
        let edits = try items.map { e -> TextEdit in
            guard let old = try e.string("old_text"), let new = try e.string("new_text") else { throw ToolFailure("Each edit needs old_text and new_text.") }
            return TextEdit(old: old, new: try linked(new))
        }
        // Matched in the text the agent read, which the server then merges into the note as it is now.
        let now = try link.store.record(n.ref)?.revision ?? 0
        let read: String
        if base == now { read = n.body } else if base > now { throw ToolFailure("base_seq is newer than the note. Read the note again.") } else {
            do { read = try await link.reaching { try await self.link.transport.revision(RevisionRequest(note: n.id, id: base)).body } } catch let e as ToolFailure where e.message == "Not found." {
                throw ToolFailure("The note has changed since that seq. Read it again, then edit.")
            }
        }
        let text: String
        do { text = try TextEdit.apply(edits, to: read) } catch { throw ToolFailure(error.message) }
        guard text != read else { throw ToolFailure("Those edits change nothing.") }
        return try await write(text, to: n, base: base)
    }

    func deleteNote(_ a: Arguments) async throws -> Value {
        let n = try note(a)
        let isMine = n.agentName != nil && n.agentName == link.me?.name, isJournal = NoteKind.isJournal(n.kind.rawValue)
        if let p = link.me?.policy {
            let owner = p.owner(of: [:], createdBy: n.createdBy)
            guard p.may(.delete, isJournal ? .journal : .notes, owner) else { throw ToolFailure(isJournal ? "Only a journal entry's own writer can delete it." : "The owner doesn't let this agent delete \(Self.whose(owner)) notes.") }
        }
        if case .rejected(let code, let reason) = try await link.send(.delete, on: n.ref) { throw await refused(code, reason) }
        return try await deleted(n.ref, n.displayTitle, isMine: isMine)
    }

    /// Sends a note's new text, which the server merges into the note as it is now.
    private func write(_ text: String, to n: Note, base: Int64) async throws -> Value {
        switch try await link.send(.noteEdit(baseRevision: base, body: text), on: n.ref) {
        case .rejected(let code, let reason): throw await refused(code, reason)
        case .merged(_, let conflicts) where conflicts > 0:
            return try await after(n.ref, ["conflicts": .int(Int64(conflicts)),
                                           "message": "Someone else changed the same lines. Theirs stayed in the note; your version is kept beside it for the owner. Don't retry."])
        case .superseded: return try await after(n.ref, ["message": "The note already said that."])
        default: return try await after(n.ref)
        }
    }

    // MARK: Commands

    /// For `bureau note edit`: the whole text, and the title, of a note as it was read a moment ago.
    public func edit(_ n: Note, text: String, title: String?) async throws -> Value {
        let text = try linked(text)   // before anything is written
        if let title, title != n.title { try await set(["title": .string(title)], on: n.ref) }
        return text == n.body ? try await after(n.ref) : try await write(text, to: n, base: try link.store.record(n.ref)?.revision ?? 0)
    }

    /// For `bureau add`, by an agent.
    public func add(_ plan: AddPlan) async throws -> Value {
        if plan.fields["evening"] != nil || plan.fields["reminder"] != nil { throw ToolFailure("Agents can give a to-do a day, but not an evening or a time.") }
        var a: Fields = ["title": .string(plan.title)]
        for key in ["notes", "when", "deadline", "tags"] { a[key] = plan.fields[key] }
        a["repeat"] = plan.repeats.map(Value.string)
        switch plan.placement {
        case .project(let id, _), .area(let id): a["list"] = .ref(id)
        default: break
        }
        return try await call("add_todo", a)
    }
}
