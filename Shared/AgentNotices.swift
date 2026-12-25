import BureauKit
import Foundation
import UserNotifications
import os
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Tells me when an agent asks something, needs me, or has done what I gave it, once a sync brings that here. On the iPhone and
/// iPad a push usually has by then, and `AgentNewsLedger` keeps the two from saying it twice. A question can be answered from
/// the notification itself.
///
/// It takes the notification centre's messages first, and hands `Reminders` the rest.
@MainActor
final class AgentNotices: NSObject, UNUserNotificationCenterDelegate {
    private static let reply = "reply"
    /// Before a to-do's id, for word that my answer to it wasn't sent. That stays until I've seen to it.
    private static let unsent = "unsent-"

    private let app: AppModel
    private let ledger: AgentNewsLedger
    private static let log = Logger(subsystem: "com.merimerimeri.bureau", category: "agents")
    private var center: UNUserNotificationCenter { .current() }
    #if os(macOS)
    private var updating: Task<Void, Never>?
    #else
    /// Runs an answer with the library open to changes and the app awake until it's sent. `isHere` says whether what it answers
    /// has been synced.
    var whileAnswering: ((_ isHere: @escaping @MainActor () -> Bool, _ answer: @escaping @MainActor () -> Void) async -> Void)?
    #endif

    init(app: AppModel, store: UserDefaults) {
        self.app = app
        ledger = AgentNewsLedger(store: store)
        super.init()
        center.delegate = self
        do {
            // With the reminders' own, since setting them replaces them all. Not from a locked screen: what I answer is what an agent goes and does.
            let answer = UNTextInputNotificationAction(identifier: Self.reply, title: "Reply", options: .authenticationRequired, textInputButtonTitle: "Send", textInputPlaceholder: "Reply…")
            let ours = UNNotificationCategory(identifier: AgentNoticeContent.category, actions: [answer], intentIdentifiers: [])
            center.setNotificationCategories([Reminders.category, ours])
        }
    }

    /// The switch in Settings.
    static var isOn: Bool { UserDefaults.standard.object(forKey: PreferenceKeys.agentNotices) as? Bool ?? true }

    /// Asks to send notifications, the first time there's an agent that could need me.
    static func allow(_ app: AppModel) async {
        guard isOn, app.connection != nil else { return }
        await ask(app)
    }

    /// Asks if I haven't been, and otherwise leads to where I can change my mind.
    static func turnOn(_ app: AppModel) async {
        await app.reminders.readPermission()
        if app.reminders.permission == .denied { app.reminders.openNotificationSettings() } else { await ask(app) }
    }

    private static func ask(_ app: AppModel) async {
        await app.reminders.readPermission()
        guard app.reminders.permission == .notAsked else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: Reminders.authorizationOptions)
        await app.reminders.readPermission()
    }

    // MARK: Following the library

    #if os(macOS)
    /// After every change to the library, once for a burst of them.
    func follow() {
        withObservationTracking { _ = app.library?.snapshot } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        // The sample library isn't real, as with reminders.
        guard app.library == nil || app.connection != nil || UserDefaults.standard.bool(forKey: "BureauSampleNotify") else { return }
        updating?.cancel()
        updating = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            // Unreadable for now, which isn't the same as disconnected.
            if app.failure == nil { await update(app.library) }
        }
    }
    #endif

    /// - Parameters:
    ///   - synced: the library has all the server had at that time.
    ///   - says: false when I can see for myself. It counts as told all the same.
    func update(_ library: Library?, synced: Date? = nil, says: Bool = true) async {
        guard let library else { return ledger.forget() }
        let all = AgentNews.all(in: library.snapshot), keys = Set(all.map(\.key)), needed = Set(all.map(\.todo))
        let seen = ledger.seen, new = ledger.new(in: all, synced: synced)
        // Answered since, here or on another device. One a push brought may be ahead of the library.
        let shown = await center.deliveredNotifications().filter { !$0.request.identifier.hasPrefix(Self.unsent) }
        let old = shown.filter { n in
            guard let todo = Self.todo(n.request) else { return false }
            let isCaughtUp = synced.map { $0 > n.date } ?? false
            if let key = n.request.content.userInfo[AgentNoticeContent.key] as? String { return !keys.contains(key) && (isCaughtUp || seen.contains(key)) }
            return !needed.contains(todo) && isCaughtUp
        }
        if !old.isEmpty { center.removeDeliveredNotifications(withIdentifiers: old.map(\.request.identifier)) }
        guard says, Self.isOn, !new.isEmpty else { return }
        if app.reminders.permission == .unknown { await app.reminders.readPermission() }
        guard app.reminders.permission == .allowed else { return }
        for news in new {
            // A push whose words couldn't be fetched has said so much already.
            let isTold = shown.contains { Self.todo($0.request) == news.todo && $0.request.content.userInfo[AgentNoticeContent.key] == nil }
            do { try await center.add(Self.request(for: news, isNew: !isTold)) } catch { Self.log.error("couldn't say that an agent needs me") }
        }
    }

    static func request(for news: AgentNews, isNew: Bool = true) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        AgentNoticeContent.fill(content, with: news, isNew: isNew)
        // As the server names them, so one takes the other's place. A to-do's own id is its reminder's.
        return UNNotificationRequest(identifier: NoticeKey.identifier(news.todo), content: content, trigger: nil)
    }

    /// The to-do of a notification that's an agent's, not a reminder.
    static func todo(_ request: UNNotificationRequest) -> UUID? { (request.content.userInfo[NoticeKey.todo] as? String).flatMap(UUID.init(uuidString:)) }

    // MARK: Notifications arriving

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        guard Self.todo(notification.request) != nil else { return await app.reminders.userNotificationCenter(center, willPresent: notification) }
        // I'm looking at Bureau, so no sound.
        return notification.request.content.interruptionLevel == .passive ? .list : [.banner, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard let id = Self.todo(request) else { return await app.reminders.userNotificationCenter(center, didReceive: response) }
        switch response.actionIdentifier {
        case Self.reply:
            guard let text = (response as? UNTextInputNotificationResponse)?.userText else { return }
            await answer(text, to: id, key: request.content.userInfo[AgentNoticeContent.key] as? String)
        case UNNotificationDefaultActionIdentifier:
            #if os(macOS)
            NSApp.activate()
            #endif
            // Not awaited: the push may be ahead of the sync that brings the to-do.
            Task {
                for _ in 0..<50 where app.library?.snapshot.todo(id) == nil { try? await Task.sleep(for: .milliseconds(200)) }
                app.reminders.revealing = id
            }
        default: break
        }
    }

    private func answer(_ text: String, to id: UUID, key: String?) async {
        guard !text.allSatisfy(\.isWhitespace) else { return }
        var sent = false
        #if os(macOS)
        sent = reply(text, to: id, key: key)
        #else
        let isHere: @MainActor () -> Bool = { [app] in app.library?.snapshot.todo(id).flatMap(AgentNews.init).map { $0.key == key } ?? false }
        await whileAnswering?(isHere) { sent = self.reply(text, to: id, key: key) }
        #endif
        // After the sync that follows, which would clear it away.
        if !sent { await sayNotSent(text, id) }
    }

    /// Answers the question the notification showed, and only that one. Otherwise it gives false, and on the iPhone and iPad
    /// keeps the words for the to-do's own field, as do the Mac's open windows.
    @discardableResult
    func reply(_ text: String, to id: UUID, key: String?) -> Bool {
        if let library = app.library, let news = library.snapshot.todo(id).flatMap(AgentNews.init), case .asks = news.kind, news.key == key {
            library.answer(id, text)
            if case .answered = library.snapshot.todo(id)?.work {
                #if os(iOS)
                AgentReplies[id] = ""
                #endif
                return true
            }
        }
        #if os(iOS)
        AgentReplies[id] = text
        #else
        for window in app.windows.allObjects where window.agentWords[id] == nil { window.agentWords[id] = text }
        #endif
        return false
    }

    private func sayNotSent(_ text: String, _ id: UUID) async {
        let content = UNMutableNotificationContent()
        content.title = "Your answer wasn’t sent"
        #if os(macOS)
        content.body = "The question may have changed. You wrote: “\(text)”"
        #else
        content.body = "The question may have changed. Open the to-do to look, and send it again."
        #endif
        content.sound = .default
        content.userInfo = [NoticeKey.todo: id.uuidString]
        // Not the question's own, which goes when it's answered.
        try? await center.add(UNNotificationRequest(identifier: Self.unsent + id.uuidString, content: content, trigger: nil))
    }
}
