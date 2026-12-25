import BureauKit
import Synchronization
import UserNotifications

/// Fills in a push about a to-do an agent has. It carries only the to-do's id and a few fixed words; the rest comes from the
/// server in a sealed request, so Apple never sees it. If that fails the fixed words stay. Never log any of it.
nonisolated final class NotificationService: UNNotificationServiceExtension {
    /// The notification on its way to the screen, handed over by whichever comes first: the answer, or the end of the time
    /// iOS gives.
    private nonisolated final class Delivery: Sendable {
        private struct Waiting: @unchecked Sendable {
            var content: UNMutableNotificationContent
            var hand: (UNNotificationContent) -> Void
        }
        private let waiting: Mutex<Waiting?>

        init(_ content: UNMutableNotificationContent, _ hand: @escaping (UNNotificationContent) -> Void) {
            waiting = Mutex(Waiting(content: content, hand: hand))
        }

        func finish(_ fill: (UNMutableNotificationContent) -> Void = { _ in }) {
            guard let w = waiting.withLock({ w in defer { w = nil }; return w }) else { return }
            fill(w.content)
            w.hand(w.content)
        }
    }

    /// Tests ask no server.
    var fetch: @Sendable (UUID) async -> Found = { await NotificationService.ask($0) }
    private var delivery: Delivery?
    private var work: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent,
              let id = (content.userInfo[NoticeKey.todo] as? String).flatMap(UUID.init(uuidString:)) else { return contentHandler(request.content) }
        let delivery = Delivery(content, contentHandler)
        self.delivery = delivery
        work = Task { [fetch] in
            let found = await fetch(id)
            guard !Task.isCancelled else { return }
            delivery.finish { Self.fill($0, found) }
        }
    }

    override func serviceExtensionTimeWillExpire() {
        delivery?.finish()
        work?.cancel()
    }

    enum Found: Sendable { case todo(Todo), gone, unknown }

    private static func ask(_ id: UUID) async -> Found {
        // Unreadable before the first unlock after a restart.
        guard let connection = try? AppGroup.keychain.load() else { return .unknown }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        // Once more: a phone that just woke may not have its network yet.
        for attempt in 0..<2 {
            do {
                guard let todo = Todo(try await connection.client(session: session).noticeTodo(id)) else { return .gone }
                return .todo(todo)
            } catch SealedClient.Failure.server(status: 404, _) { return .gone } catch {
                if attempt == 0 { try? await Task.sleep(for: .seconds(1)) }
            }
        }
        return .unknown
    }

    private static func fill(_ content: UNMutableNotificationContent, _ found: Found) {
        switch found {
        case .unknown: return
        case .gone: AgentNoticeContent.over(content, nil)
        case .todo(let todo):
            guard let news = AgentNews(todo) else { return AgentNoticeContent.over(content, todo) }
            AgentNoticeContent.fill(content, with: news, isNew: AgentNewsLedger(store: AppGroup.defaults).tell(news))
        }
    }
}
