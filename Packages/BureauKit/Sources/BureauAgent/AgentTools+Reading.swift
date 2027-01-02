import BureauCore
import BureauKit
import Foundation

extension AgentTools {
    // MARK: One thing, for a model

    /// A model pays for every word, so a row has only what isn't usual: no empty fields, and names rather than ids where a name does.
    func row(_ t: Todo, in list: ListTarget? = nil) -> Value {
        let s = library.snapshot, project = s.projectID(of: t)
        var f: Fields = ["id": short(t.id), "title": .string(Self.cut(t.title, 200))]
        if t.state != .open { f["state"] = .string(t.state.rawValue) }
        if !(t.when.map { $0 <= library.today } == true && list == .builtin(.today)) { f["when"] = t.when.map { .string($0.description) } }
        f["deadline"] = t.deadline.map { .string($0.description) }
        f["repeats"] = repeats(t)
        if list?.listID != project.map(ListID.project) { f["project"] = s.project(project).map { .string($0.title) } }
        if project == nil, list?.listID != t.area.map(ListID.area) { f["area"] = s.area(t.area).map { .string($0.title) } }
        if !t.tags.isEmpty { f["tags"] = .array(t.tags.map(Value.string)) }
        if t.focus { f["focus"] = true }
        if t.needsYou { f["needs_owner"] = true }
        f["by"] = t.agentName.map(Value.string)
        f["given_to"] = t.assignee.map(Value.string)
        if !t.notes.isEmpty { f["has_notes"] = true }
        return .object(f)
    }

    /// In words, or only that it does where this version can't read how.
    private func repeats(_ t: Todo) -> Value? { t.isRepeating ? t.rule.map { .string($0.summary) } ?? true : nil }

    func row(_ n: Note) -> Value {
        let s = library.snapshot
        var f: Fields = ["id": short(n.id), "title": .string(Self.cut(n.displayTitle, 200)), "edited": .string(Day(n.editedAt, calendar: library.calendar).description)]
        if n.kind != .note { f["kind"] = .string(n.kind.rawValue) }
        let project = s.projectID(of: n)
        f["project"] = s.project(project).map { .string($0.title) }
        if project == nil { f["area"] = s.area(s.areaID(of: n)).map { .string($0.title) } }
        if n.folder != nil { f["folder"] = .string(folderName(n.folder)) }
        if !n.tags.isEmpty { f["tags"] = .array(n.tags.map(Value.string)) }
        f["by"] = n.agentName.map(Value.string)
        if !n.preview.isEmpty { f["starts"] = .string(Self.cut(n.preview, 100)) }
        return .object(f)
    }

    /// With those it's in: `Recipes › Bread`.
    private func folderName(_ id: UUID?) -> String { library.snapshot.path(of: id).map(\.title).joined(separator: " › ") }

    /// The folders in a place, each with those in it.
    private func folders(in place: NotePlace) -> Value? {
        let here = library.snapshot.folders(in: place)
        guard !here.isEmpty else { return nil }
        return .array(here.map { f in
            var out: Fields = ["id": short(f.id), "title": .string(f.title)]
            out["folders"] = folders(in: NotePlace(folder: f.id))
            return .object(out)
        })
    }

    private func name(_ id: UUID?, _ title: String?) -> Value? {
        guard let id, let title else { return nil }
        return .object(["id": short(id), "title": .string(title)])
    }

    func todoValue(_ t: Todo) -> Value {
        let s = library.snapshot, project = s.projectID(of: t), area = s.areaID(of: t)
        var f: Fields = ["id": short(t.id), "link": .string(RecordLink.url(t.id)), "title": .string(t.title), "state": .string(t.state.rawValue),
                         "by": .string(who(t.createdBy)), "made": .string(local(t.createdAt))]
        if !t.notes.isEmpty { f["notes"] = .string(t.notes) }
        f["when"] = t.when.map { .string($0.description) }
        if t.evening { f["evening"] = true }
        if t.focus { f["focus"] = true }
        f["deadline"] = t.deadline.map { .string($0.description) }
        f["reminder"] = t.reminder.map { .string(local($0)) }
        f["project"] = name(project, s.project(project)?.title)
        f["area"] = name(area, s.area(area)?.title)
        f["heading"] = s.heading(t.heading).map { .string($0.title) }
        if !t.tags.isEmpty { f["tags"] = .array(t.tags.map(Value.string)) }
        if !t.checklist.isEmpty { f["checklist"] = .array(t.checklist.map { .object($0.done ? ["title": .string($0.title), "done": true] : ["title": .string($0.title)]) }) }
        f["repeats"] = repeats(t)
        if t.needsYou { f["needsYou"] = true }
        f["given_to"] = t.assignee.map(Value.string)
        f["progress"] = t.progress.map(Value.string)
        f["your_question"] = t.question.map(Value.string)
        f["owner_reply"] = t.reply.map(Value.string)
        f["result"] = t.result.map { name($0, s.note($0)?.displayTitle) ?? short($0) }
        f["completed"] = t.completedAt.map { .string(local($0)) }
        f["finished_by"] = t.completedBy.map { .string(who($0)) }
        let images = AttachmentLink.ids(in: t.notes).count
        if images > 0 { f["images"] = .int(Int64(images)) }
        return .object(f)
    }

    /// The most of a note's text in one answer. Clients cut a longer one off, or put it somewhere the model has to go and look.
    static let maxPart = 40_000

    /// A note's `seq` is its text's own revision, which is what an edit is based on: moving or pinning it changes nothing
    /// an edit cares about.
    func noteValue(_ n: Note, body: Bool, from: Int = 1) -> Value {
        let s = library.snapshot, area = s.areaID(of: n), project = s.projectID(of: n)
        var f: Fields = ["id": short(n.id), "link": .string(RecordLink.url(n.id)), "title": .string(n.displayTitle), "kind": .string(n.kind.rawValue),
                         "by": .string(who(n.createdBy)), "made": .string(local(n.createdAt)), "edited": .string(local(n.editedAt)),
                         "seq": .int((try? link.store.record(n.ref))?.revision ?? 0)]
        if n.updatedBy != n.createdBy { f["last_changed_by"] = .string(who(n.updatedBy)) }
        f["project"] = name(project, s.project(project)?.title)
        if let folder = n.folder { f["folder"] = name(folder, folderName(folder)) }
        f["area"] = name(area, s.area(area)?.title)
        if !n.tags.isEmpty { f["tags"] = .array(n.tags.map(Value.string)) }
        guard body else { return .object(f) }
        let rest = n.body.dropFirst(from - 1), part = rest.prefix(Self.maxPart)
        f["body"] = .string(String(part))
        if part.endIndex < n.body.endIndex {
            f["next_from"] = .int(Int64(from + Self.maxPart))
            f["message"] = "There's more of this note: read it again with from set to next_from."
        }
        if let scan = n.scan, n.page != nil {
            f["page"] = .string(scan.place)
            f["reading"] = .string(n.isUnread ? "Nobody has transcribed this page yet: view_images shows it." : scan.readBy + ". view_images shows the page itself.")
        }
        let images = AttachmentLink.ids(in: n.body).count
        if images > 0 { f["images"] = .int(Int64(images)) }
        return .object(f)
    }

    func readNote(_ a: Arguments) throws -> Value {
        let n = try note(a), from = try a.number("from", 1)
        guard from == 1 || from <= n.body.count else { throw ToolFailure("The note ends before that. Leave from out to read it from the start.") }
        return noteValue(n, body: true, from: from)
    }

    /// As a model knows them.
    func who(_ actor: Actor) -> String {
        switch actor {
        case .user: "owner"
        case .agent(let name, _): name
        case .system: "Bureau"
        }
    }

    /// In the owner's time, with its offset.
    func local(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(dateSeparator: .dash, dateTimeSeparator: .standard, timeSeparator: .colon, timeZoneSeparator: .colon,
                                               includingFractionalSeconds: false, timeZone: library.calendar.timeZone))
    }

    static func cut(_ s: String, _ length: Int) -> String { s.count <= length ? s : s.prefix(length - 1) + "…" }

    // MARK: Lists

    func list(_ a: Arguments) throws -> Value {
        let name = try a.required("list"), limit = try a.limit(100)
        switch name.lowercased().trimmingCharacters(in: .whitespaces) {
        case "journal", "agent notes": try needs(.journal, "the journal")
        case "notes", "handwritten": try needs(.notes, "notes")
        // It has both, and an agent sees what it may of them.
        case "inbox" where link.me?.policy.mayAny(.read, .notes) == true: break
        case let name where Resolve.builtins[name] != nil: try needs(.todos, "to-dos")
        default: break
        }
        if let id = ["notes": ListID.notes, "journal": .journal, "agent notes": .journal, "handwritten": .handwritten][name.lowercased().trimmingCharacters(in: .whitespaces)] {
            var out: Fields = ["list": .string(name.lowercased())]
            addNotes(in: id, limit, to: &out)
            return .object(out)
        }
        let target = try target(name, builtins: true, folders: true)
        guard case .object(var out) = list(target, limit: limit) else { return .null }
        if !library.snapshot.notes(in: target.listID).isEmpty { addNotes(in: target.listID, limit, to: &out) }
        return .object(out)
    }

    private func addNotes(in list: ListID, _ limit: Int, to out: inout Fields) {
        let all = library.snapshot.notes(in: list)
        out["notes"] = .array(all.prefix(limit).map { row($0) })
        if all.count > limit { out["more_notes"] = .int(Int64(all.count - limit)) }
    }

    func list(_ target: ListTarget, limit: Int) -> Value {
        let content = library.list(target.listID)
        var out: Fields = ["list": .string(Printer(snapshot: library.snapshot, today: library.today, calendar: library.calendar).title(of: target))], left = limit
        if case .project(let p) = target {
            out["id"] = short(p.id)
            if !p.notes.isEmpty { out["about"] = .string(p.notes) }
            out["deadline"] = p.deadline.map { .string($0.description) }
        }
        if case .area(let a) = target { out["id"] = short(a.id) }
        if case .folder(let f) = target { out["id"] = short(f.id) }
        if ![.inbox, .today].contains(target.listID), !NotePlace(target.listID).isInbox { out["folders"] = folders(in: NotePlace(target.listID)) }
        let shown = target == .builtin(.logbook) ? content.finishedLast(limit) : content
        out["sections"] = .array(shown.sections.compactMap { section in
            guard !section.todos.isEmpty, left > 0 else { return nil }
            let todos = section.todos.prefix(left)
            left -= todos.count
            var f: Fields = ["todos": .array(todos.map { section.kind == .finishedByAgents ? finishedRow($0, in: target) : row($0, in: target) })]
            f["title"] = section.title.map(Value.string)
            if case .day(let d) = section.kind { f["day"] = .string(d.description) }
            return .object(f)
        })
        if content.count > limit { out["more"] = .int(Int64(content.count - limit)) }
        if !content.projects.isEmpty { out["projects"] = .array(content.projects.map { .object(["id": short($0.id), "title": .string($0.title)]) }) }
        if !content.suggested.isEmpty { out["suggested"] = .array(content.suggested.prefix(limit).map { row($0) }) }
        return .object(out)
    }

    /// One in the Logbook's section for agents, which says neither who finished it nor when.
    private func finishedRow(_ t: Todo, in list: ListTarget) -> Value {
        guard case .object(var f) = row(t, in: list) else { return .null }
        f["finished_by"] = t.completedBy?.agentName.map(Value.string)
        f["completed"] = t.completedAt.map { .string(Day($0, calendar: library.calendar).description) }
        return .object(f)
    }

    func projects() -> Value {
        let s = library.snapshot
        func project(_ p: Project) -> Value {
            var f: Fields = ["id": short(p.id), "title": .string(p.title)]
            let headings = s.headings.filter { $0.project == p.id && !$0.archived }.map { Value.string($0.title) }
            if !headings.isEmpty { f["headings"] = .array(headings) }
            f["folders"] = folders(in: NotePlace(project: p.id))
            f["by"] = p.createdBy.agentName.map(Value.string)
            return .object(f)
        }
        func area(_ a: Area) -> Value {
            var f: Fields = ["id": short(a.id), "title": .string(a.title), "projects": .array(s.projects.filter { $0.isOpen && $0.area == a.id }.map(project))]
            f["folders"] = folders(in: NotePlace(area: a.id))
            return .object(f)
        }
        let open = s.projects.filter(\.isOpen)
        var out: Fields = [
            "areas": .array(s.areas.map(area)),
            "projects_without_area": .array(open.filter { s.area($0.area) == nil }.map(project)),
        ]
        out["folders_without_area"] = folders(in: NotePlace())
        let tags = library.allTags
        if !tags.isEmpty { out["tags"] = .array(tags.prefix(100).map(Value.string)) }
        return .object(out)
    }

    // MARK: Searching

    func find(_ a: Arguments) async throws -> Value {
        let query = try a.required("query"), limit = try a.limit(20), type = try a.string("type"), words = SearchWords(query)
        guard type == nil || ["todos", "notes", "handwritten", "journal"].contains(type) else { throw ToolFailure("type must be todos, notes, handwritten or journal.") }
        switch type {
        case "todos": try needs(.todos, "to-dos")
        case "journal", "agent notes": try needs(.journal, "the journal")
        case .some: try needs(.notes, "notes")
        case nil: break
        }
        let list = try a.string("list").map { try target($0, builtins: false, folders: true).listID }, s = library.snapshot
        var out: Fields = [:]
        func add(_ key: String, _ rows: [Value]) {
            out[key] = .array(Array(rows.prefix(limit)))
            if rows.count > limit { out["more_" + key] = .int(Int64(rows.count - limit)) }
        }
        if type == nil || type == "todos" {
            let found = library.search(query, limit: 5000).filter { t in
                switch list {
                case .project(let p)?: s.projectID(of: t) == p
                case .area(let a)?: s.areaID(of: t) == a
                case .folder?: false
                default: true
                }
            }
            add("todos", found.map { t in
                guard case .object(var f) = row(t) else { return .null }
                f["match"] = Self.line(of: words, in: ([t.notes] + t.checklist.map(\.title)).joined(separator: "\n")).map(Value.string)
                return .object(f)
            })
        }
        if type != "todos" {
            let found = await library.findNotes(query, limit: 5000).filter { n in
                let n = n.note
                guard type == nil || type == "journal" && n.kind == .journal || type == "handwritten" && n.kind == .handwritten || type == "notes" && n.kind == .note else { return false }
                return switch list {
                case .project(let p)?: s.projectID(of: n) == p
                case .folder(let f)?: s.isFolder(n.folder, within: f)
                case .area(let a)?: s.areaID(of: n) == a
                default: true
                }
            }
            add("notes", found.map { n in
                guard case .object(var f) = row(n.note) else { return .null }
                if let line = Self.line(of: words, in: n.note.body) { (f["match"], f["starts"]) = (.string(line), nil) }
                return .object(f)
            })
        }
        return .object(out)
    }

    /// The line of a text that a search leads to, or the part of a long one around the words.
    static func line(of words: SearchWords, in text: String, longest: Int = 240) -> String? {
        guard let place = words.place(in: text) else { return nil }
        let s = text as NSString, line = s.lineRange(for: place)
        guard line.length > longest else { return s.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines) }
        let from = max(line.location, min(place.location - 60, NSMaxRange(line) - longest))
        let r = s.rangeOfComposedCharacterSequences(for: NSRange(location: from, length: min(longest, NSMaxRange(line) - from)))
        return (r.location > line.location ? "…" : "") + s.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines) + (NSMaxRange(r) < NSMaxRange(line) ? "…" : "")
    }

    // MARK: What changed

    /// Since when: by the clock, or after what the server had when `next_since` was given. That one misses nothing that was
    /// changed before it on a device that was offline, and doesn't depend on whose clock is right.
    private struct Since { var date: Date, seq: Int64? }

    private struct Change { var at: UInt64, ref: RecordRef, title: String, by: Actor, what: String, fields: [String] }

    private func since(_ a: Arguments) throws -> Since {
        var text = try a.string("since")?.trimmingCharacters(in: .whitespaces) ?? "24h", seq: Int64?
        if let mark = text.lastIndex(of: "#"), let n = Int64(text[text.index(after: mark)...]) {
            // A server put back from a backup counts again from there.
            if n >= 0, try n <= link.store.cursor() { seq = n }
            text = String(text[..<mark])
        }
        return Since(date: try date(text), seq: seq)
    }

    private func date(_ text: String) throws -> Date {
        for (unit, seconds) in ["h": 3600.0, "d": 86_400] where text.lowercased().hasSuffix(unit) {
            if let n = Double(text.dropLast()), n > 0, n < 100_000 { return library.now().addingTimeInterval(-n * seconds) }
        }
        if let date = Schema.date(text) { return date }
        if let day = Day(text) { return day.date(calendar: library.calendar) }
        throw ToolFailure("since must be a time like 2026-12-21T18:00:00Z, a day like 2026-12-21, or how far back, like 24h or 7d.")
    }

    private func changes(since: Since) throws -> [Change] {
        let from = UInt64(max(0, since.date.timeIntervalSince1970) * 1000)
        // Going back a month finds what a device had been keeping, without reading the whole library.
        let read = since.seq == nil ? from : from - min(from, 30 * 86_400_000)
        return try link.store.records(of: [.todo, .note, .project, .folder, .area, .heading], changedSince: read).filter { s in !s.purged && since.seq.map { s.seq > $0 } ?? true }.compactMap { s -> Change? in
            guard let at = s.clocks.values.map(\.millis).max() else { return nil }
            let recent = s.clocks.filter { $0.value.millis >= min(from, at) }
            let made = s.clocks.values.map(\.millis).min() == at || recent.count == s.clocks.count
            return Change(at: at, ref: s.ref, title: (s.ref.type == .note ? Note(s)?.displayTitle : nil) ?? s.fields["title"]?.string ?? "", by: s.updatedBy,
                          what: s.deleted ? "deleted" : made ? "created" : s.fields["state"] == "completed" && recent["state"] != nil ? "completed" : "changed",
                          fields: s.deleted || made ? [] : recent.keys.filter { !$0.hasPrefix("_") && !Schema.placementFields.contains($0) }.sorted())
        }.sorted { $0.at > $1.at }
    }

    func activity(_ a: Arguments) throws -> Value {
        let changed = try changes(since: since(a)), limit = try a.limit(100)
        var out: Fields = ["changes": .array(changed.prefix(limit).map { c in
            var f: Fields = ["type": .string(c.ref.type.rawValue), "id": short(c.ref.id), "title": .string(Self.cut(c.title, 200)), "by": .string(who(c.by)),
                             "at": .string(local(Date(timeIntervalSince1970: Double(c.at) / 1000))), "change": .string(c.what)]
            if !c.fields.isEmpty { f["fields"] = .array(c.fields.map(Value.string)) }
            return .object(f)
        })]
        if changed.count > limit { out["more"] = .int(Int64(changed.count - limit)) }
        return .object(out)
    }

    func noteForTonight() -> Value {
        guard let n = library.nightlyNote else { return .object(["note": .null, "message": "The owner left no note for tonight."]) }
        return .object(["note": noteValue(n, body: true)])
    }

    // MARK: Catching up

    private enum Most { static let given = 10, due = 8, waiting = 5, today = 20, changes = 24, changesOfAKind = 8, lists = 12 }

    func catchUp(_ a: Arguments) throws -> Value {
        guard let me = link.me else { throw ToolFailure("Can't tell who this agent is right now. Try again.") }
        let since = try since(a), p = me.policy
        let day = Date.FormatStyle(locale: Locale(identifier: "en_US_POSIX"), calendar: library.calendar, timeZone: library.calendar.timeZone).weekday(.wide)
        // Later in the day a model has seen Today, and pays for it again only where it changed.
        let isLater = a.has("since"), changes = try changes(since: since)
        var out: Fields = ["you": you(me, briefly: isLater), "now": .string(local(library.now())),
                           "next_since": .string("\(local(library.now()))#\(try link.store.cursor())"), "weekday": .string(library.now().formatted(day))]
        out["owner_rules"] = rules.map(Value.string)
        if p.mayAny(.read, .todos) {
            let mine = library.snapshot.todos.filter { $0.isOpen && $0.worker == me.name }
            func order(_ t: Todo) -> Int { isAnswered(t) ? 0 : t.work == .given ? 1 : 2 }
            let waiting = mine.filter { t in if case .asking? = t.work { true } else { false } }, waitingIDs = Set(waiting.map(\.id))
            // The next copy of one that repeats is there as soon as the last is done, and can't be finished before its day.
            func isLaterCopy(_ t: Todo) -> Bool { t.isRepeating && !isAnswered(t) && (t.when.map { $0 > library.today } ?? false) }
            let given = mine.filter { !waitingIDs.contains($0.id) && !isLaterCopy($0) }.sorted { (order($0), $0.deadline?.description ?? "9") < (order($1), $1.deadline?.description ?? "9") }
            part("given_to_you", given.map(work), Most.given, &out)
            part("waiting_for_owner", waiting.map(work), Most.waiting, &out)
            let today = library.list(.today), new = Set(changes.map(\.ref.id)), seen = Day(since.date, calendar: library.calendar)
            // What wasn't in it on the day of the last check-in is new too, though nobody touched it.
            let shown = isLater ? today.allTodos.filter { t in new.contains(t.id) || [t.when, t.deadline].contains { $0.map { $0 > seen } ?? false } } : today.allTodos
            part(isLater ? "new_in_today" : "today", shown.prefix(Most.today).map { row($0, in: .builtin(.today)) }, Most.today, &out, of: shown.count)
            if !isLater {
                let ids = Set(today.allTodos.map(\.id)), week = library.today.adding(days: 7, calendar: library.calendar)
                let due = library.list(.deadlines).allTodos.filter { !ids.contains($0.id) && ($0.deadline.map { $0 <= week } ?? false) }
                part("due_within_a_week", due.map { row($0) }, Most.due, &out)
            }
            if isLater { out["today_count"] = .int(Int64(today.count)) }
            // The keys come out in the order of the alphabet, so this is read first.
            let kinds = [("answered", 0), ("new", 1), ("started", 2)].compactMap { name, n in
                let count = given.count { order($0) == n }
                return count > 0 ? "\(count) \(name)" : nil
            }
            out["attention"] = .string(kinds.isEmpty ? "Nothing is waiting for you. Unless you were asked for something, there's nothing to do or to report."
                                       : "To-dos for you: \(kinds.joined(separator: ", ")). Do these first.")
            if !today.suggested.isEmpty { out["suggestions_waiting"] = .int(Int64(today.suggested.count)) }
        }
        if Permission.Kind.allCases.contains(where: { p.mayAny(.read, $0) }) { out["changed"] = changed(changes, since: since.date, me.name) }
        return .object(out)
    }

    private func part(_ name: String, _ rows: [Value], _ most: Int, _ out: inout Fields, of count: Int? = nil) {
        guard !rows.isEmpty || name == "today" else { return }
        out[name] = .array(Array(rows.prefix(most)))
        let count = count ?? rows.count
        if count > most { out["more_" + name] = .int(Int64(count - most)) }
    }

    /// A to-do this agent has to do, with where it stands.
    private func work(_ t: Todo) -> Value {
        guard case .object(var f) = row(t) else { return .null }
        (f["given_to"], f["needs_owner"], f["has_notes"]) = (nil, nil, nil)
        if !t.notes.isEmpty { f["notes"] = .string(Self.cut(t.notes, 300)) }
        switch t.work {
        case .answered(let reply)?:
            f["status"] = "answered"
            f["your_question"] = t.question.map { .string(Self.cut($0, 300)) }
            f["owner_reply"] = .string(Self.cut(reply, 1000))
        case .asking(let question)?:
            f["your_question"] = .string(Self.cut(question, 300))
        case .working(let progress)?:
            (f["status"], f["progress"]) = ("started", .string(progress))
            f["progress_at"] = progressDate(t).map { .string(local($0)) }
            // For another conversation, which hasn't read it.
            f["owner_reply"] = t.reply.map { .string(Self.cut($0, 1000)) }
        default: f["status"] = "new"
        }
        return .object(f)
    }

    /// The owner has replied, and the agent hasn't said that it's gone on since.
    func isAnswered(_ t: Todo) -> Bool { t.reply != nil && !t.hasGoneOn }

    /// When it last said how a to-do is going.
    func progressDate(_ t: Todo) -> Date? {
        (try? link.store.record(t.ref))?.clocks["progress"].map { Date(timeIntervalSince1970: Double($0.millis) / 1000) }
    }

    private func you(_ me: AgentSelf, briefly: Bool) -> Value {
        let p = me.policy, s = library.snapshot
        var f: Fields = ["name": .string(me.name)]
        if !briefly { f["may"] = .object(may(p)) }
        if !me.scope.everything, !briefly {
            let lists = s.areas.filter { me.scope.areas.contains($0.id) }.map(\.title) + s.projects.filter { me.scope.projects.contains($0.id) }.map(\.title)
                + (me.scope.unfiled ? ["what's in no list"] : [])
            f["only_in"] = .array((lists.prefix(Most.lists) + (lists.count > Most.lists ? ["and \(lists.count - Most.lists) more"] : [])).map(Value.string))
        }
        if let limits = me.limits, let today = me.today {
            func left(_ kind: AgentLimits.Kind) -> Value { .int(Int64(max(0, limits[kind] - today[kind]))) }
            var l: Fields = [:]
            if p.may(.create, .todos) { l["todos"] = left(.suggestions) }
            if p.permissions.contains(.ask) { l["questions_and_flags"] = left(.needsYou) }
            if p.may(.create, .notes) || p.may(.create, .journal) { l["notes"] = left(.notes) }
            if p.changesOthers { l["changes_to_what_isnt_yours"] = left(.changes) }
            if !l.isEmpty { f["left_today"] = .object(l) }
        }
        return .object(f)
    }

    /// "update": "its own", said to the agent: yours, the owner's, other agents'.
    private func may(_ p: AgentPolicy) -> Fields {
        var out: Fields = [:]
        for kind in Permission.Kind.allCases {
            let words = Permission.Action.allCases.compactMap { action -> String? in
                if action == .create { return p.may(.create, kind) ? "create" : nil }
                return reach(action, kind, p).map { "\(action.rawValue) \($0)" }
            }
            out[kind.rawValue] = .string(words.isEmpty ? "nothing" : words.joined(separator: "; "))
        }
        out["ask_or_flag"] = .bool(p.permissions.contains(.ask))
        return out
    }

    /// Whose it may do that to, in words. nil: nobody's.
    func reach(_ action: Permission.Action, _ kind: Permission.Kind, _ p: AgentPolicy) -> String? {
        let owners = Permission.Owner.allCases.filter { p.may(action, kind, $0) }
        if owners.isEmpty { return nil }
        return owners.count == Permission.Owner.allCases.count ? "any" : owners.map(Self.whose).joined(separator: " and ")
    }

    static func whose(_ owner: Permission.Owner) -> String {
        switch owner {
        case .own: "your own"
        case .yours: "the owner's"
        case .others: "other agents'"
        }
    }

    /// By whom and what they did, so that neither is said again for each.
    private func changed(_ all: [Change], since: Date, _ me: String) -> Value? {
        guard !all.isEmpty else { return nil }
        let others = all.filter { $0.by.agentName != me }
        var groups: [(by: String, what: String, rows: [Value], count: Int)] = [], left = Most.changes
        for c in others {
            let by = who(c.by), i = groups.firstIndex { $0.by == by && $0.what == c.what } ?? groups.count
            if i == groups.count { groups.append((by, c.what, [], 0)) }
            groups[i].count += 1
            guard left > 0, groups[i].rows.count < Most.changesOfAKind else { continue }
            left -= 1
            var f: Fields = ["id": short(c.ref.id), "title": .string(Self.cut(c.title, 100))]
            if c.ref.type != .todo { f["type"] = .string(c.ref.type.rawValue) }
            groups[i].rows.append(.object(f))
        }
        var out: Fields = ["since": .string(local(since))]
        if !groups.isEmpty { out["by_others"] = .array(groups.map { g in
            var f: Fields = ["by": .string(g.by), "change": .string(g.what), "what": .array(g.rows)]
            if g.count > g.rows.count { f["more"] = .int(Int64(g.count - g.rows.count)) }
            return .object(f)
        }) }
        if all.count > others.count { out["by_you"] = .int(Int64(all.count - others.count)) }
        return .object(out)
    }
}
