@testable import Bureau
import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
import UserNotifications

/// What the notification extension makes of a push. The simulator never runs it for one.
@Suite struct NotificationServiceTests {
    private func push(_ found: NotificationService.Found, _ id: UUID, late: Bool = false) async -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        (content.title, content.body, content.sound) = ("Bureau", "Something needs you", .default)
        content.userInfo = [NoticeKey.todo: id.uuidString]
        let service = NotificationService()
        service.fetch = { _ in
            if late { try? await Task.sleep(for: .seconds(60)) }
            return found
        }
        return await withCheckedContinuation { done in
            service.didReceive(UNNotificationRequest(identifier: "x", content: content, trigger: nil)) { nonisolated(unsafe) let content = $0; done.resume(returning: content) }
            if late { service.serviceExtensionTimeWillExpire() }
        }
    }

    private func todo(_ id: UUID, _ fields: Fields) throws -> Todo {
        let all = Fields(uniqueKeysWithValues: [("title", "Compare venues"), ("state", "open"), ("assignee", "claude-code")]).merging(fields) { $1 }
        return try #require(Todo(RecordState(ref: RecordRef(.todo, id), fields: all, clocks: [:], deleted: false, createdBy: .user(device: "t"), updatedBy: .user(device: "t"), seq: 1)))
    }

    @Test func itSaysWhoAsksWhatOnce() async throws {
        let id = UUID(), asks = try todo(id, ["question": "May or June?", "needsYou": true])
        let first = await push(.todo(asks), id)
        #expect((first.title, first.subtitle, first.body) == ("Claude Code asks", "Compare venues", "May or June?"))
        #expect(first.categoryIdentifier == AgentNoticeContent.category && first.sound != nil && first.userInfo[AgentNoticeContent.key] != nil)
        let again = await push(.todo(asks), id)
        #expect(again.sound == nil && again.interruptionLevel == .passive)
    }

    @Test func withoutTheServerTheFixedWordsStay() async throws {
        #expect(await push(.unknown, UUID()).body == "Something needs you")
        #expect(await push(.gone, UUID(), late: true).body == "Something needs you")
        let answered = await push(.todo(try todo(UUID(), ["question": "May or June?", "reply": "June"])), UUID())
        #expect(answered.title == "All settled" && answered.sound == nil && answered.categoryIdentifier.isEmpty)
    }
}
