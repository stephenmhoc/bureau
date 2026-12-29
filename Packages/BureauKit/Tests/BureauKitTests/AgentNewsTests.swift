import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// What an agent's question does to Today, and what I'm told of it.
@MainActor
@Suite struct AgentNewsTests {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "test"), node: "test"))
    let ledger = AgentNewsLedger(store: UserDefaults(suiteName: "news-\(UUID().uuidString)")!)

    private func ask(_ question: String, _ id: UUID) {
        library.set(RecordRef(.todo, id), ["assignee": "claude-code", "question": .string(question), "reply": .null, "needsYou": true])
    }
    private var news: [AgentNews] { AgentNews.all(in: library.snapshot) }

    @Test func aToDoThatNeedsMeIsInTodayUntilAnswered() throws {
        let later = try #require(library.addProject("Later", area: nil))
        library.set(RecordRef(.project, later), ["when": .string(library.today.adding(days: 9, calendar: library.calendar).description)])
        let id = try #require(library.addTodo("Plan the offsite", at: .inbox)), hidden = try #require(library.addTodo("Book it", at: .project(later)))
        #expect(library.badge(.today) == 0)
        ask("May or June?", id)
        ask("Which one?", hidden)
        #expect(Set(library.list(.today).allTodos.map(\.id)) == [id, hidden] && library.badge(.today) == 2)

        // Put in another place there, it still has no date.
        let session = ListSession(library: library, list: .today)
        session.drop([id], into: session.content.sections[0].kind, at: 0)
        #expect(library.snapshot.todo(id)?.when == nil)

        library.answer(id, "June")
        library.answer(hidden, "The first")
        #expect(library.list(.today).allTodos.isEmpty && library.badge(.today) == 0)
    }

    @Test func theWordsSayWhoAndWhat() throws {
        let id = try #require(library.addTodo("Plan the offsite", at: .inbox))
        #expect(news.isEmpty)
        ask("May or June?", id)
        let asks = try #require(news.first)
        #expect(asks.words.title == "Claude Code asks" && asks.words.subtitle == "Plan the offsite" && asks.words.body == "May or June?")
        #expect(!asks.isQuiet && !asks.key.contains("June"))
        ask("July?", id)
        #expect(news.first?.key != asks.key)
        library.answer(id, "June")
        #expect(news.isEmpty)
        library.complete(id)
        #expect(news.isEmpty, "I finished that one")
    }

    @Test func nothingIsToldTwice() throws {
        let id = try #require(library.addTodo("Plan the offsite", at: .inbox))
        ask("From before?", id)
        #expect(ledger.new(in: news).isEmpty, "the first look isn't news")
        ask("May or June?", id)
        // The push came before the sync.
        let pushed = try #require(news.first)
        #expect(ledger.tell(pushed) && !ledger.tell(pushed))
        #expect(ledger.new(in: []).isEmpty && ledger.seen.isEmpty)
        #expect(ledger.new(in: news).isEmpty && ledger.seen == [pushed.key])
        // The sync came before the push.
        ask("July?", id)
        #expect(ledger.new(in: news).map(\.key) == news.map(\.key) && ledger.new(in: news).isEmpty)
        #expect(!ledger.tell(try #require(news.first)))
        // Answered, and asked the same again.
        library.answer(id, "No")
        _ = ledger.new(in: news)
        ask("July?", id)
        #expect(ledger.new(in: news).count == 1)
    }

    /// Answered on the Mac before this phone ever synced the question.
    @Test func aPushThatsOverIsForgottenAtTheNextSync() throws {
        let id = try #require(library.addTodo("Plan the offsite", at: .inbox))
        ask("May or June?", id)
        let pushed = try #require(news.first), then = Date.now
        _ = ledger.new(in: [])
        #expect(ledger.tell(pushed, now: then))
        _ = ledger.new(in: [], synced: then - 1)
        #expect(!ledger.tell(pushed))
        _ = ledger.new(in: [], synced: then + 1)
        #expect(ledger.tell(pushed), "asked again, it's news")
    }
}
