import BureauKit
import CryptoKit
import Foundation
import UIKit
import UserNotifications
import os

/// Tells me when an agent asks something or needs me, if Bureau finds out while it isn't on screen: after a sync in the
/// background, when iOS allows one. The question can be answered from the notification itself.
///
/// It takes the notification centre's messages first, and hands `Reminders` the rest.
@MainActor
final class AgentNotices: NSObject, UNUserNotificationCenterDelegate {
    private enum Name {
        static let category = "agent-asks", reply = "reply", todo = "todo", key = "ask"
    }

    /// Something an agent waits for me to do.
    struct Ask: Equatable {
        var todo: UUID
        var agent: String
        var title: String
        /// nil: it only says the to-do needs me.
        var question: String?
        /// Another question about the same to-do is another ask. It holds none of its words.
        var key: String {
            let words = question.map { q in SHA256.hash(data: Data(q.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() } ?? "needs-you"
            return "\(todo.uuidString) \(words)"
        }
    }

    private let app: AppModel
    private let store: UserDefaults
    private static let told = "agentAsksTold"
    private static let log = Logger(subsystem: "com.merimerimeri.bureau", category: "agents")
    private var center: UNUserNotificationCenter { .current() }

    init(app: AppModel, store: UserDefaults = .standard) {
        (self.app, self.store) = (app, store)
        super.init()
        center.delegate = self
        Task {
            // Beside those `Reminders` set.
            let answer = UNTextInputNotificationAction(identifier: Name.reply, title: "Reply", options: [], textInputButtonTitle: "Send", textInputPlaceholder: "Reply…")
            let ours = UNNotificationCategory(identifier: Name.category, actions: [answer], intentIdentifiers: [])
            center.setNotificationCategories(await center.notificationCategories().filter { $0.identifier != Name.category }.union([ours]))
        }
    }

    /// Asks to send notifications, the first time a to-do is given to an agent.
    static func allow(_ app: AppModel) async {
        guard app.connection != nil, app.reminders.permission == .notAsked else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: Reminders.authorizationOptions)
        await app.reminders.readPermission()
    }

    static func asks(in s: LibrarySnapshot) -> [Ask] {
        s.todos.compactMap { t in
            guard t.isOpen else { return nil }
            let title = t.title.isEmpty ? "New To-Do" : t.title
            if case .asking(let question) = t.work, let agent = t.worker { return Ask(todo: t.id, agent: AgentStyle.name(agent), title: title, question: question) }
            guard t.needsYou, let agent = t.agentName else { return nil }
            return Ask(todo: t.id, agent: AgentStyle.name(agent), title: title)
        }
    }

    /// The asks I haven't been told of. All there are count as told from here on, and the very first time none are new.
    func new(in s: LibrarySnapshot) -> [Ask] {
        let asks = Self.asks(in: s), before = store.stringArray(forKey: Self.told)
        let keys = asks.map(\.key).sorted()
        if keys != before { store.set(keys, forKey: Self.told) }
        return before.map { before in asks.filter { !before.contains($0.key) } } ?? []
    }

    /// After the library changed. On screen I can see them for myself.
    func update(_ library: Library?, onScreen: Bool) async {
        guard let library else { store.removeObject(forKey: Self.told); return }
        let new = new(in: library.snapshot), waiting = Set(Self.asks(in: library.snapshot).map(\.key))
        // Answered since, here or on another device.
        let old = await center.deliveredNotifications().filter { n in (n.request.content.userInfo[Name.key] as? String).map { !waiting.contains($0) } ?? false }
        if !old.isEmpty { center.removeDeliveredNotifications(withIdentifiers: old.map(\.request.identifier)) }
        // `onScreen` isn't true yet while a launch is on its way there.
        guard !onScreen, UIApplication.shared.applicationState == .background, !new.isEmpty, app.reminders.permission == .allowed else { return }
        let reminded = Set(library.reminderPlan().items.map(\.id))
        for ask in new {
            do { try await center.add(Self.request(for: ask, hasReminder: reminded.contains(ask.todo))) } catch { Self.log.error("couldn't say that an agent asks") }
        }
    }

    /// - Parameter hasReminder: its reminder is scheduled under the to-do's id, which must not be replaced. Any other id
    ///   `Reminders` takes for something old, and clears away at the next change.
    static func request(for ask: Ask, hasReminder: Bool) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        if let question = ask.question {
            (content.title, content.subtitle, content.body) = ("\(ask.agent) asks", ask.title, question)
            content.categoryIdentifier = Name.category
        } else {
            (content.title, content.body) = ("\(ask.agent) needs you", ask.title)
        }
        content.sound = .default
        content.threadIdentifier = "agents"
        content.userInfo = [Name.todo: ask.todo.uuidString, Name.key: ask.key]
        return UNNotificationRequest(identifier: (hasReminder ? "ask-" : "") + ask.todo.uuidString, content: content, trigger: nil)
    }

    // MARK: Notifications arriving

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await app.reminders.userNotificationCenter(center, willPresent: notification)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = (response.notification.request.content.userInfo[Name.todo] as? String).flatMap(UUID.init(uuidString:)) else {
            return await app.reminders.userNotificationCenter(center, didReceive: response)
        }
        switch response.actionIdentifier {
        case Name.reply:
            guard let text = (response as? UNTextInputNotificationResponse)?.userText else { return }
            var sent = false
            await app.reminders.whileResponding? { sent = self.reply(text, to: id) }
            // After the sync that follows, which would clear it away.
            if !sent { await sayNotSent(id) }
        case UNNotificationDefaultActionIdentifier: app.reminders.revealing = id
        default: break
        }
    }

    /// Answers, or keeps the words for the to-do's own field and gives false.
    @discardableResult
    func reply(_ text: String, to id: UUID) -> Bool {
        guard !text.allSatisfy(\.isWhitespace) else { return true }
        if let library = app.library, library.snapshot.todo(id)?.isAsking == true {
            library.answer(id, text)
            if case .answered = library.snapshot.todo(id)?.work { AgentReplies[id] = ""; return true }
        }
        AgentReplies[id] = text
        return false
    }

    private func sayNotSent(_ id: UUID) async {
        let content = UNMutableNotificationContent()
        content.title = "Your answer wasn’t sent"
        content.body = "Open the to-do to send it again."
        content.sound = .default
        content.userInfo = [Name.todo: id.uuidString]
        // Never under the to-do's own id, where a reminder may be waiting.
        try? await center.add(UNNotificationRequest(identifier: "ask-" + id.uuidString, content: content, trigger: nil))
    }
}
