import BureauCore
import BureauWire
import Foundation
import Testing

@Suite struct AgentInfoTests {
    /// The app leaves a limit out that the server doesn't have yet.
    @Test func saysWhetherTheServerLimitsNotes() throws {
        let new = AgentInfo(name: "scout", scope: .all, permissions: may("read.notes"), paused: false, createdAt: Date(timeIntervalSince1970: 1), lastUsed: nil, keys: 1, expiresAt: nil,
                            limits: AgentLimits(suggestions: 7, needsYou: 3, notes: 2), today: AgentUsage(day: "2026-12-22", notes: 2, blockedNotes: 1))
        let sent = try JSONEncoder().encode(new)
        let back = try JSONDecoder().decode(AgentInfo.self, from: sent)
        #expect(back == new && back.limitsNotes)

        var json = try #require(JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect(json["limitsNotes"] == nil)
        json["limits"] = ["suggestions": 7, "needsYou": 3]
        json["today"] = ["day": "2026-12-22", "suggestions": 1, "needsYou": 0, "blockedSuggestions": 0, "blockedNeedsYou": 0]
        let old = try JSONDecoder().decode(AgentInfo.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(!old.limitsNotes && old.limits?.suggestions == 7 && old.today?.suggestions == 1)

        json["limits"] = nil
        json["today"] = nil
        let older = try JSONDecoder().decode(AgentInfo.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(!older.limitsNotes && older.limits == nil)
    }
}
