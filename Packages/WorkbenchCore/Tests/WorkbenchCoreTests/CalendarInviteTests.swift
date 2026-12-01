import Foundation
import Testing

@testable import WorkbenchCore

struct CalendarInviteTests {
    private func item(day: String, eta: String = "", at: String) -> Item {
        Item(
            task: HelperSpec.team.task, day: WorkDay(day)!, scope: "", source: .whatsapp, citeFirst: 1, citeLast: 1,
            start: WorkDay(day)!.start, end: WorkDay(day)!.start,
            fields: ["text": "Call with Tattwamashi", "eta": eta, "at": at], quote: "1:30 krte", run: RunID(1))
    }

    private func clock(_ date: Date?) -> String? {
        date.map {
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: $0)
            return String(
                format: "%04d-%02d-%02d %02d:%02d", parts.year!, parts.month!, parts.day!, parts.hour!, parts.minute!)
        }
    }

    @Test func aTimeIsOnItsDueDayOrElseTheDayItWasSaid() {
        #expect(clock(item(day: "2026-11-25", at: "13:30").startsAt) == "2026-11-25 13:30")
        #expect(clock(item(day: "2026-11-25", eta: "2026-11-27", at: "09:05").startsAt) == "2026-11-27 09:05")
        for bad in ["", "1:30pm", "25:00", "13:61", "soon"] {
            #expect(item(day: "2026-11-25", at: bad).startsAt == nil, "\(bad)")
        }
        #expect(clock(item(day: "2026-11-25", at: "9:00").startsAt) == "2026-11-25 09:00")
    }

    @Test func theInviteIsOneEventInUTCWithItsTextEscaped() throws {
        let start = try #require(ISO8601DateFormatter().date(from: "2026-11-25T08:00:00Z"))
        let text = CalendarInvite.ics(
            title: "Call; pick tasks, start", start: start, minutes: 30, notes: "“1:30 krte”\nfrom WhatsApp",
            id: "item-82", now: start)
        #expect(text.hasPrefix("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n") && text.hasSuffix("END:VCALENDAR\r\n"))
        #expect(text.contains("\r\nDTSTART:20261125T080000Z\r\nDTEND:20261125T083000Z\r\n"))
        #expect(text.contains(#"SUMMARY:Call\; pick tasks\, start"#))
        #expect(text.contains(#"DESCRIPTION:“1:30 krte”\nfrom WhatsApp"#))
        #expect(text.contains("\r\nUID:item-82@workbench\r\n"))
        #expect(text.components(separatedBy: "BEGIN:VEVENT").count == 2)
    }

    @Test func factsAskForTheTimeOfDay() throws {
        let field = try #require(HelperSpec.team.fields.first { $0.name == "at" })
        #expect(field.kind == .text(required: false) && field.meaning.contains("HH:mm"))
        #expect(
            HelperSpec.teamTelegram.fields == HelperSpec.team.fields
                && HelperSpec.teamMail.fields == HelperSpec.team.fields)
    }
}
