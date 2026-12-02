import Foundation
import Testing

@testable import WorkbenchCore

@Suite struct MyTasksTests {
    private let today = WorkDay(containing: t0)

    @Test func quickAddReadsDayAndTimeAndKeepsTheRestAsText() {
        let parsed = QuickTask.parse("call Ravi tomorrow 5pm", now: t0)
        #expect(parsed == QuickTask(text: "call Ravi", due: today.adding(days: 1), at: "17:00"))
    }

    @Test func quickAddWithoutDateWordsKeepsAllTextAndNoDue() {
        #expect(QuickTask.parse("email Ravi", now: t0) == QuickTask(text: "email Ravi", due: nil, at: nil))
    }

    @Test func quickAddWithOnlyATimeIsDueToday() {
        #expect(QuickTask.parse("5pm standup", now: t0) == QuickTask(text: "standup", due: today, at: "17:00"))
    }

    @Test(
        arguments: [
            ("pay rent on friday", "pay rent", 4, nil),
            ("review deck in 3 days at 9:30am", "review deck", 3, "09:30"),
            ("book flights by 2 Oct", "book flights", 11, nil),
            ("call bank today 17:15", "call bank", 0, "17:15"),
            ("send invoice monday", "send invoice", 7, nil),
        ] as [(String, String, Int, String?)])
    func quickAddReadsCommonPhrasings(input: String, text: String, days: Int, at: String?) {
        #expect(QuickTask.parse(input, now: t0) == QuickTask(text: text, due: today.adding(days: days), at: at))
    }

    @Test(arguments: [
        "pay what is due", "figure out what's next", "sign off on", "send 2 decks to Ravi", "make 2 decisions",
        "review 3 marketing plans", "send 3 novels to Neel", "Sun Pharma follow up", "sat with Asha on pricing",
    ])
    func ordinaryWordsAreNeverReadAsDates(input: String) {
        #expect(QuickTask.parse(input, now: t0) == QuickTask(text: input, due: nil, at: nil))
    }

    @Test func punctuationNextToADayOrTimeIsIgnored() {
        let tomorrow = today.adding(days: 1)
        #expect(
            QuickTask.parse("call Ravi tomorrow, 5pm", now: t0)
                == QuickTask(text: "call Ravi", due: tomorrow, at: "17:00"))
        #expect(QuickTask.parse("call Ravi tomorrow.", now: t0) == QuickTask(text: "call Ravi", due: tomorrow, at: nil))
    }

    @Test func aNumberBeforeAWordDoesNotHideALaterDay() {
        #expect(
            QuickTask.parse("decide 2 vendors by friday", now: t0)
                == QuickTask(text: "decide 2 vendors", due: today.adding(days: 4), at: nil))
    }

    @Test func wordsThatOnlyLookLikeDatesStayInTheText() {
        #expect(QuickTask.parse("update may release notes", now: t0).text == "update may release notes")
    }

    @Test func anAddedTaskIsATypedItemWithNoRunInItsFolderAndOpen() throws {
        let store = try makeStore()
        let due = today.adding(days: 2)
        let id = try #require(try store.addTask(QuickTask(text: "Send deck", due: due, at: "09:30"), folder: "f1"))
        let item = try #require(try store.queries.openMyTasks().first { $0.id == id })
        #expect(item.task == MyTasks.task && item.source == .typed && item.run == nil && item.quote == "Send deck")
        #expect(item["asks"] == "you" && item["eta"] == due.description && item["at"] == "09:30")
        #expect(item["text"] == "Send deck" && item["folder"] == "f1")
        #expect(try store.addTask(QuickTask(text: "  ", due: nil, at: nil), folder: nil) == nil)
    }

    @Test func deleteRemovesOnlyYourTasksAndMoveChangesTheFolder() throws {
        let store = try makeStore()
        let mine = try #require(try store.addTask(QuickTask(text: "A", due: nil, at: nil), folder: nil))
        let deal = try store.writer.write { db in
            try Store.insertItem(
                db, task: DealAction.task, run: nil, day: today, scope: "", source: .typed, cite: (0, 0),
                span: (t0, t0), fields: ["kind": "commitment", "text": "Call"], quote: "Call", at: t0)
        }
        try store.moveTask(mine, toFolder: "f2")
        #expect(try store.queries.openMyTasks().first?["folder"] == "f2")
        try store.moveTask(mine, toFolder: nil)
        #expect(try store.queries.openMyTasks().first?.fields["folder"] == nil)
        try store.deleteTask(mine)
        try store.deleteTask(deal)
        #expect(try store.queries.openMyTasks().isEmpty)
        #expect(try store.queries.dealActions().count == 1)
    }
}
