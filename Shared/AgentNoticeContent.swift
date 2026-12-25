import BureauKit
import UserNotifications

/// How an agent's news looks as a notification, whether the app makes it or the extension fills in a push.
nonisolated enum AgentNoticeContent {
    /// The one with Reply.
    static let category = "agent-asks"
    /// Which news it was, beside the to-do's id.
    static let key = "ask"

    /// - Parameter isNew: I haven't been told yet. If I have, it only takes the place of what's there.
    static func fill(_ content: UNMutableNotificationContent, with news: AgentNews, isNew: Bool) {
        let words = news.words
        (content.title, content.subtitle, content.body) = (words.title, words.subtitle ?? "", words.body)
        content.categoryIdentifier = if case .asks = news.kind { category } else { "" }
        content.threadIdentifier = "agents"
        content.userInfo[NoticeKey.todo] = news.todo.uuidString
        content.userInfo[key] = news.key
        quiet(content, isNew ? news.isQuiet : true)
    }

    /// Answered or taken back while the push was on its way. iOS shows a push whatever its extension says, so it says so.
    static func over(_ content: UNMutableNotificationContent, _ todo: Todo?) {
        content.title = "All settled"
        content.subtitle = ""
        content.body = todo.map { $0.title.isEmpty ? "New To-Do" : $0.title } ?? "A to-do that needed you no longer does."
        content.categoryIdentifier = ""
        quiet(content, true)
    }

    private static func quiet(_ content: UNMutableNotificationContent, _ isQuiet: Bool) {
        content.sound = isQuiet ? nil : .default
        content.interruptionLevel = isQuiet ? .passive : .active
    }
}
