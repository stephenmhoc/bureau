import AppIntents
import BureauKit
import Foundation

/// A list in Shortcuts, Siri and a widget's settings: a built-in one, a project or an area.
struct ListEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "List"
    static let defaultQuery = ListQuery()

    let id: String
    @Property(title: "Name") var name: String
    /// The area a project is in.
    let area: String?

    var list: ListID { ListID(token: id) ?? .today }

    var displayRepresentation: DisplayRepresentation {
        let symbol = switch list {
        case .project: "circle"
        case .area: "square.stack"
        case .inbox: "tray"
        case .today: "star"
        case .upcoming: "calendar"
        case .anytime: "menubar.rectangle"
        case .someday: "archivebox"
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
                                        ListEntity(.anytime, name: "Anytime"), ListEntity(.someday, name: "Someday"), ListEntity(.deadlines, name: "Deadlines")]

    static func all(in s: LibrarySnapshot) -> [ListEntity] {
        builtIn + s.projects.filter { $0.isOpen && !$0.title.isEmpty }.map { ListEntity(.project($0.id), name: $0.title, area: s.area($0.area)?.title) }
            + s.areas.filter { !$0.title.isEmpty }.map { ListEntity(.area($0.id), name: $0.title) }
    }
}

struct ListQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ListEntity] {
        let wanted = Set(identifiers)
        return try await all().filter { wanted.contains($0.id) }
    }

    /// On a locked phone, only one that's called just that: a choice of several would read out their names.
    func entities(matching string: String) async throws -> [ListEntity] {
        let all = try await all(), known = ListEntity.builtIn.filter { $0.name.localizedStandardContains(string) }
        guard await Replica.isLocked() else { return all.filter { $0.name.localizedStandardContains(string) } }
        return known.isEmpty ? Array(all.filter { $0.name.localizedCaseInsensitiveCompare(string) == .orderedSame }.prefix(1)) : known
    }

    func suggestedEntities() async throws -> [ListEntity] { await Replica.isLocked() ? ListEntity.builtIn : try await all() }

    func defaultResult() async -> ListEntity? { ListEntity.builtIn.first }

    /// The built-in lists are there even before connecting.
    private func all() async throws -> [ListEntity] {
        await MainActor.run { (try? Replica.read { ListEntity.all(in: $0) }) ?? ListEntity.builtIn }
    }
}
