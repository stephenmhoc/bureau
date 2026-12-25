import BureauCore
import Foundation

public extension SealedClient {
    /// Gives the server this device's push token, or with none takes it back.
    @discardableResult
    func setNoticeToken(_ request: NoticeTokenRequest) async throws -> NoticeTokenResponse {
        try await call(Wire.Route.noticeToken, request, timeout: 20)
    }

    /// The to-do a notification is about. 404 when it's gone, or isn't for this device.
    func noticeTodo(_ id: UUID) async throws -> RecordState {
        try await call(Wire.Route.noticeTodo, NoticeTodoRequest(todo: id), timeout: 10)
    }
}
