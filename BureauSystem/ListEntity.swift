import AppIntents
import BureauKit
import Foundation

/// A list in Shortcuts, Siri and a widget's settings: a built-in one, a project or an area.
struct ListEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "List"
    static let defaultQuery = ListQuery()

    let id: String
    @Property(title: "Name") var name: String
    /// The area a project is in, or what a folder is in.
    let area: String?

    var list: ListID { ListID(token: id) ?? .today }

    var displayRepresentation: DisplayRepresentation {
        let symbol = switch list {
        case .project: "circle"
        case .area: "square.stack"
        case .folder: "folder"
        case .inbox: "tray"
        case .today: "star"
        case .upcoming: "calendar"
        case .anytime: "menubar.rectangle"
        case .deadlines: "flag"
        default: "list.bullet"
        }
        return DisplayRepresentation(title: "\(name)", subtitle: area.map { "\($0)" }, image: .init(systemName: symbol))
    }

    init(_ list: ListID, name: String, area: String? = nil) {
        id = list.token
        self.area = area
        self.name = name
    }

    /// The lists worth a widget or a shortcut. The Logbook and Trash aren't.
    static let builtIn: [ListEntity] = [ListEntity(.today, name: "Today"), ListEntity(.inbox, name: "Inbox"), ListEntity(.upcoming, name: "Upcoming"),
                                        ListEntity(.anytime, name: "Anytime"), ListEntity(.deadlines, name: "Deadlines")]

    static func all(in s: LibrarySnapshot, inbox: Bool = true) -> [ListEntity] {
        builtIn.filter { inbox || $0.list != .inbox } + s.projects.filter { $0.isOpen && !$0.title.isEmpty }.map { ListEntity(.project($0.id), name: $0.title, area: s.area($0.area)?.title) }
            + s.areas.filter { !$0.title.isEmpty }.map { ListEntity(.area($0.id), name: $0.title) }
    }
}

extension ListEntity {
    /// Folders, which only notes go in.
    static func folders(in s: LibrarySnapshot) -> [ListEntity] {
        s.folders.filter { !$0.title.isEmpty }.map { f in
            ListEntity(.folder(f.id), name: f.title, area: s.path(of: f.folder).last?.title ?? s.homeTitle(project: f.project, area: f.area))
        }
    }
}

struct ListQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ListEntity] {
        // As they're written now: what was a folder of notes is an area.
        let wanted = Set(identifiers.map { ListID(token: $0)?.token ?? $0 })
        // A folder is only ever chosen where a note goes.
        return try await all(folders: true).filter { wanted.contains($0.id) }
    }

    /// On a locked phone, only one that's called just that, without its area: a choice of several would read out their names.
    func entities(matching string: String) async throws -> [ListEntity] {
        let all = try await all()
        guard await Replica.isLocked() else { return all.filter { $0.name.localizedStandardContains(string) } }
        if let named = all.first(where: { $0.name.localizedCaseInsensitiveCompare(string) == .orderedSame }) { return [named] }
        return ListEntity.builtIn.filter { $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async throws -> [ListEntity] { await Replica.isLocked() ? ListEntity.builtIn : try await all() }

    func defaultResult() async -> ListEntity? { ListEntity.builtIn.first }

    /// The built-in lists are there even before connecting.
    private func all(folders: Bool = false) async throws -> [ListEntity] {
        await MainActor.run {
            let inbox = Replica.hasInbox()
            let all = (try? Replica.read { ListEntity.all(in: $0, inbox: inbox) + (folders ? ListEntity.folders(in: $0) : []) }) ?? ListEntity.builtIn
            return Replica.isLocked() ? all.map { ListEntity($0.list, name: $0.name) } : all
        }
    }
}
