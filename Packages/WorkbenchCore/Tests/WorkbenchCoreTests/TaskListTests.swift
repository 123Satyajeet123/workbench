import Foundation
import Testing

@testable import WorkbenchCore

@Suite struct TaskListTests {
    private let today = WorkDay(containing: t0)

    private func eta(_ days: Int) -> String { today.adding(days: days).description }

    private func make(_ candidates: [Item], findings: [Item] = []) -> TaskList {
        TaskLists.make(candidates, findings: findings, today: today, now: t0, folder: { _ in "" }, notSame: [])
    }

    private func finding(_ id: Int64, severity: String) -> Item {
        Item(
            id: id, task: HelperSpec.derailment.task, day: today, scope: "", source: .whatsapp, citeFirst: 1,
            citeLast: 1, start: t0, end: t0, fields: ["severity": severity, "text": "Payments slipped"],
            quote: "Payments slipped", run: nil)
    }

    private func closed(_ item: Item, at: Date = t0) -> Item {
        var item = item
        item.closed = Item.Closed(outcome: "done", quote: nil, at: at)
        return item
    }

    @Test func rowsFallIntoBucketsByTheirEarliestDueDay() {
        let list = make([
            taskFact(1, text: "Reply to Asha", person: "Asha", eta: eta(-1), asks: "you"),
            taskFact(2, text: "Send invoice", person: "Raj", eta: eta(0)),
            taskFact(3, text: "Book venue", eta: eta(3), task: MyTasks.task, asks: "you"),
            taskFact(4, text: "Plan offsite", person: "Meera", eta: eta(10), asks: "you"),
            taskFact(5, text: "Read contract", task: MyTasks.task, asks: "you"),
        ])
        #expect(list.sections.map(\.bucket) == [.overdue, .today, .thisWeek, .later, .noDate])
        #expect(list.sections.map { $0.rows.map(\.id) } == [[1], [2], [3], [4], [5]])
        #expect(list.sections.map { $0.rows[0].reason } == [.asks, .promised, .yours, .asks, .yours])
        #expect(list.dueNowCount == 2 && !list.isEmpty)
    }

    @Test func anUndatedAlertIsInTodayAheadOfAsks() {
        let list = make(
            [taskFact(1, text: "Reply to Asha", person: "Asha", eta: eta(0), asks: "you")],
            findings: [finding(9, severity: "act")])
        #expect(list.sections.map(\.bucket) == [.today])
        #expect(list.sections[0].rows.map(\.reason) == [.alert, .asks])
    }

    @Test func withinADayATimedRowComesFirstThenByKind() {
        var timed = taskFact(1, text: "Call bank", eta: eta(0), task: MyTasks.task, asks: "you")
        timed.fields["at"] = "09:00"
        let list = make([
            taskFact(2, text: "Send invoice", person: "Raj", eta: eta(0)),
            timed,
            taskFact(3, text: "Reply to Asha", person: "Asha", eta: eta(0), asks: "you"),
        ])
        #expect(list.sections[0].rows.map(\.id) == [1, 3, 2])
    }

    @Test func waitingFactsAndWatchFindingsGoUnderWaitingNotTheList() {
        let list = make(
            [taskFact(1, text: "Get API keys", person: "Neel", asks: "waiting")],
            findings: [finding(9, severity: "watch")])
        #expect(list.sections.isEmpty)
        #expect(list.waiting.map(\.id) == [1, 9] && list.waiting.map(\.reason) == [.waiting, .watch])
        #expect(list.dueNowCount == 0)
    }

    @Test func aFyiFactIsNotATaskEvenOnceItsDayComes() {
        let list = make([
            taskFact(1, text: "Release goes out", person: "Raj", eta: eta(2), asks: ""),
            taskFact(2, text: "Payroll runs", person: "Raj", eta: eta(0), asks: ""),
            taskFact(3, text: "Interviews in Kanpur", person: "Raj", eta: eta(-1), asks: ""),
            taskFact(4, text: "Office closed", person: "Raj", asks: ""),
        ])
        #expect(list.isEmpty)
    }

    @Test func anUndatedAskWithNoNewsForAWeekGoesQuietButYourOwnAndDatedOnesDoNot() {
        let list = make([
            taskFact(1, text: "Reply to Asha", person: "Asha", asks: "you", day: today.adding(days: -8)),
            taskFact(2, text: "Send Raj the invoice", person: "Raj", day: today.adding(days: -7)),
            taskFact(3, text: "Book venue", task: MyTasks.task, asks: "you", day: today.adding(days: -30)),
            taskFact(4, text: "Plan offsite", person: "Meera", eta: eta(-9), asks: "you", day: today.adding(days: -10)),
        ])
        #expect(list.sections.map(\.bucket) == [.overdue, .noDate, .quiet])
        #expect(list.sections.map { $0.rows.map(\.id) } == [[4], [2, 3], [1]])
        #expect(TaskBucket.quiet.title == "Gone quiet")
    }

    @Test func aFyiFactYouGaveAFutureDueDayStaysInTheList() {
        var moved = taskFact(1, text: "Release goes out", person: "Raj", eta: eta(2), asks: "")
        moved.fields["edited"] = "eta"
        let list = make([moved])
        #expect(list.sections.map(\.bucket) == [.thisWeek] && list.sections.first?.rows.first?.reason == .due)
    }

    @Test func aMergedRowLeadsWithTheNewestWordingAndTheEarliestDueAndTime() throws {
        var mail = taskFact(
            2, text: "send the seed deck to Ravi", person: "Ravi", eta: eta(0), source: .mail, task: "mail")
        mail.fields["at"] = "10:00"
        let list = make([taskFact(1, text: "Send Ravi the seed deck", person: "Ravi", eta: eta(1)), mail])
        let row = try #require(list.sections.first?.rows.first)
        #expect(row.lead.id == 2 && row.due == today)
        #expect(row.startsAt == mail.startsAt && row.startsAt != nil)
    }

    @Test func aMergedRowLeadsWithYourEditOverNewerWording() throws {
        var edited = taskFact(1, text: "Send Ravi the final deck", person: "Ravi", eta: eta(0))
        edited.fields["edited"] = "text"
        let list = make([
            edited,
            taskFact(2, text: "send the seed deck to Ravi", person: "Ravi", eta: eta(0), source: .mail, task: "mail"),
        ])
        #expect(try #require(list.sections.first?.rows.first).lead.id == 1)
    }

    @Test func theSameTaskFromTwoSourcesIsOneRowWithBothSources() {
        let list = make([
            taskFact(1, text: "Send Ravi the seed deck", person: "Ravi", eta: eta(0)),
            taskFact(2, text: "send the seed deck to Ravi", person: "Ravi", eta: eta(1), source: .mail, task: "mail"),
        ])
        let row = try? #require(list.sections.first?.rows.first)
        #expect(list.sections.map(\.bucket) == [.today])
        #expect(row?.open.compactMap(\.id) == [1, 2] && row?.sources == ["WhatsApp", "Mail"] && row?.due == today)
    }

    @Test func aMergedRowWithAClosedMemberSaysWhereItClosed() {
        let list = make([
            taskFact(1, text: "Send Ravi the seed deck", person: "Ravi", eta: eta(0)),
            closed(
                taskFact(
                    2, text: "Send Ravi the seed deck", person: "Ravi", eta: eta(0), source: .gitlab, task: "gitlab")),
        ])
        let row = list.sections.first?.rows.first
        #expect(row?.open.compactMap(\.id) == [1] && row?.closed.compactMap(\.id) == [2])
        #expect(row?.closedIn == "GitLab" && row?.id == 1)
    }

    @Test func aRowWithOnlyASnoozedOpenMemberAndAClosedOneIsNotShown() {
        var snoozed = taskFact(1, text: "Send Ravi the seed deck", person: "Ravi", eta: eta(0))
        snoozed.hiding = .snoozed(until: today.adding(days: 2).start)
        let list = make([
            snoozed,
            closed(
                taskFact(
                    2, text: "Send Ravi the seed deck", person: "Ravi", eta: eta(0), source: .gitlab, task: "gitlab")),
        ])
        #expect(list.isEmpty)
    }

    @Test func yourOwnTasksNeverMerge() {
        let list = make([
            taskFact(1, text: "Send Ravi the seed deck", person: "Ravi", eta: eta(0), task: MyTasks.task, asks: "you"),
            taskFact(2, text: "Send Ravi the seed deck", person: "Ravi", eta: eta(0)),
        ])
        #expect(list.sections.first?.rows.count == 2)
    }

    @Test func sourceNamesFollowTheSourceAndYourTasks() {
        #expect(TaskLists.sourceName(taskFact(1, text: "a", task: MyTasks.task)) == "You")
        #expect(TaskLists.sourceName(taskFact(2, text: "a", source: .telegram)) == "Telegram")
        #expect(TaskLists.sourceName(taskFact(3, text: "a", source: .call)) == "Call")
    }
}
