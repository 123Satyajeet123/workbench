import Foundation
import Testing
import WorkbenchCore

@testable import WorkbenchUI

struct CalendarHandoffTests {
    private func fact(at: String) -> Item {
        let day = WorkDay("2026-11-25")!
        return Item(
            id: 82, task: HelperSpec.team.task, day: day, scope: "", source: .whatsapp, citeFirst: 1, citeLast: 1,
            start: day.start, end: day.start,
            fields: ["person": "Tattwamashi", "text": "Call with Tattwamashi", "eta": "2026-11-25", "at": at],
            quote: "1:30 krte", run: RunID(1))
    }

    @Test func aFactWithATimeBecomesAHalfHourEventAndOneWithoutDoesNot() throws {
        let invite = try #require(CalendarHandoff.invite(fact(at: "13:30"), title: "Call with Tattwamashi"))
        let start = try #require(fact(at: "13:30").startsAt)
        #expect(invite.contains("DTSTART:\(CalendarInvite.stamp(start))"))
        #expect(invite.contains("DTEND:\(CalendarInvite.stamp(start.addingTimeInterval(30 * 60)))"))
        #expect(invite.contains("SUMMARY:Call with Tattwamashi") && invite.contains("UID:item-82@workbench"))
        #expect(invite.contains(#"Tattwamashi: “1:30 krte”\nFrom Mochi"#))
        #expect(CalendarHandoff.invite(fact(at: ""), title: "Call") == nil)
    }
}
