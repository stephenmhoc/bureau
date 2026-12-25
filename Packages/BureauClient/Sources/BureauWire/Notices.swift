import BureauCore
import Foundation

/// How an iPhone or iPad hears from its server through Apple's push service while Bureau isn't open. Apple is given a to-do's
/// id and a few fixed words, never anything of mine: the device asks its server for the rest, sealed.
public extension Wire.Route {
    /// The calling device's push token, or that it has none any more.
    static let noticeToken = "/v1/notices/token"
    /// The to-do a notification is about.
    static let noticeTodo = "/v1/notices/todo"
}

/// Which of Apple's two push services a token is for: apps signed for development have their own.
public enum PushEnvironment: String, Codable, Sendable, CaseIterable { case sandbox, production }

public struct NoticeTokenRequest: Codable, Sendable, Equatable {
    /// In hex. nil: this device wants no more pushes.
    public var token: String?
    public var environment: PushEnvironment
    /// Whether to say when an agent needs me or finishes something. Without it there are only silent hints to sync.
    public var alerts: Bool

    public init(token: String?, environment: PushEnvironment, alerts: Bool) {
        (self.token, self.environment, self.alerts) = (token, environment, alerts)
    }

    /// Apple says not to rely on a token's size, so only the absurd is refused.
    public var isValid: Bool {
        token.map { $0.count >= 16 && $0.count <= 512 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } } ?? true
    }
}

public struct NoticeTokenResponse: Codable, Sendable, Equatable {
    /// Whether the server can send any.
    public var sends: Bool
    public init(sends: Bool) { self.sends = sends }
}

public struct NoticeTodoRequest: Codable, Sendable, Equatable {
    public var todo: UUID
    public init(todo: UUID) { self.todo = todo }
}

/// What the server puts in a push beside Apple's own keys, and what the app and its extension look for in one.
public enum NoticeKey {
    /// The to-do's id.
    public static let todo = "todo"
    /// There when an agent finished it rather than needing me.
    public static let done = "done"
    /// One per to-do, so another about the same one takes its place.
    public static func identifier(_ todo: UUID) -> String { "ask-" + todo.uuidString }
}
