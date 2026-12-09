import Foundation
import Testing

@testable import WorkbenchCore

@Suite struct BriefTests {
    private let day = WorkDay(containing: t0)

    private func item(_ id: Int64, _ text: String, _ state: Mark = .proposed, eta: String = "") -> Item {
        var item = Item(
            id: id, task: "team.ledger", day: day, scope: "", source: .whatsapp, citeFirst: id, citeLast: id,
            start: t0, end: t0, fields: ["person": "Asha", "kind": "blocker", "text": text, "eta": eta], quote: text,
            run: 1)
        item.state = state
        return item
    }

    private func source(_ id: Int64, _ text: String, _ state: Mark = .proposed) -> Briefer.Source {
        Briefer.Source(machine: "Pip", fields: ["person", "kind", "text"], item: item(id, text, state))
    }

    private func briefer(_ reply: String) throws -> (Briefer, ScriptedModel) {
        let scripted = ScriptedModel(reply)
        return (Briefer(model: RecordedModel(scripted, store: try makeStore())), scripted)
    }

    @Test func aLineIsKeptOnlyWhenItCitesItemsItWasGiven() async throws {
        let (briefer, _) = try briefer(
            #"""
            {"headline":"Asha is blocked on the OTA push.","lines":[
            {"kind":"stuck","basis":"seen","text":"Asha waits for the OTA push.","cites":[1]},
            {"kind":"next","basis":"inferred","text":"Ask Debayan to push the OTA.","cites":[1,2]},
            {"kind":"ask","basis":"seen","text":"Asha asks you to approve the push.","cites":[1]},
            {"kind":"happened","basis":"seen","text":"Made up.","cites":[99]},
            {"kind":"happened","basis":"seen","text":"Uncited.","cites":[]}]}
            """#)
        let brief = try #require(
            try await briefer.brief(
                open: [source(1, "no OTA yet")], closed: [source(2, "flashed", .confirmed)], at: t0, key: "k"))
        #expect(brief.lines.map(\.kind) == [.ask, .stuck, .next], "asks first")
        #expect(brief.lines.map(\.basis) == [.seen, .seen, .inferred])
        #expect(brief.headline == "Asha is blocked on the OTA push." && !brief.isQuiet)
        #expect(brief.dropped == 2 && brief.run != nil && brief.at == t0 && brief.key == "k")
    }

    @Test func theInputListsOpenTasksThenWhatClosedToday() async throws {
        let (briefer, scripted) = try briefer(#"{"headline":"Quiet.","lines":[]}"#)
        _ = try await briefer.brief(
            open: [source(1, "no OTA yet")], closed: [source(2, "flashed", .confirmed)], at: t0, key: "k")
        let input = try #require(scripted.inputs.withLock { $0.first })
        let open = #"[1] Pip · person=Asha kind=blocker text=no OTA yet — "no OTA yet" — unmarked"#
        #expect(input.hasPrefix("Now: "))
        let parts = input.components(separatedBy: "\nOpen:\n")
        #expect(parts.count == 2)
        let rest = parts[1].components(separatedBy: "\nClosed today:\n")
        #expect(rest.count == 2 && rest[0].contains(open) && rest[1].contains("[2] Pip") && rest[1].contains("— right"))
    }

    @Test func noOpenTasksAndNothingClosedMakesNoCall() async throws {
        let (empty, scripted) = try briefer(#"{"headline":"","lines":[]}"#)
        #expect(try await empty.brief(open: [], closed: [], at: t0, key: "k") == nil)
        #expect(scripted.inputs.withLock { $0.isEmpty })
    }

    @Test func aBriefHasAtMostFiveLinesAndIsQuietWithoutAsksOrStuck() async throws {
        let many = (0..<12).map { _ in #"{"kind":"happened","basis":"seen","text":"Done.","cites":[1]}"# }
            .joined(separator: ",")
        let (long, _) = try briefer("{\"headline\":\"Quiet day.\",\"lines\":[\(many)]}")
        let brief = try #require(try await long.brief(open: [source(1, "done")], closed: [], at: t0, key: "k"))
        #expect(brief.lines.count == 5 && Briefer.maximumLines == 5, "up to five lines")
        #expect(brief.isQuiet, "nothing asked or stuck: quiet")
    }

    @Test func theKeyChangesWithWordingDueReasonAndClosesButNotWithOrder() {
        let a = TaskRow(open: [item(1, "ship OTA")], closed: [], reason: .asks)
        let b = TaskRow(open: [item(2, "review deck")], closed: [], reason: .yours)
        let keyOf = { (rows: [TaskRow], closed: [Item]) in
            NowBrief.key(day: day, rows: rows, created: [], closed: closed)
        }
        #expect(keyOf([b, a], []) == keyOf([a, b], []))
        var edited = a
        edited.open[0].fields["text"] = "ship OTA today"
        #expect(keyOf([edited, b], []) != keyOf([a, b], []))
        var due = a
        due.open[0].fields["eta"] = "2026-12-08"
        #expect(keyOf([due, b], []) != keyOf([a, b], []))
        var timed = a
        timed.open[0].fields["at"] = "15:00"
        #expect(keyOf([timed, b], []) != keyOf([a, b], []))
        var reason = a
        reason.reason = .due
        #expect(keyOf([reason, b], []) != keyOf([a, b], []))
        #expect(keyOf([a, b], [item(9, "done")]) != keyOf([a, b], []))
    }

    @Test func theKeyChangesWithTheDayTheRowsDueAndWhatWasCreatedToday() {
        let a = TaskRow(open: [item(1, "ship OTA")], closed: [], reason: .asks)
        let key = NowBrief.key(day: day, rows: [a], created: [], closed: [])
        #expect(NowBrief.key(day: day.adding(days: 1), rows: [a], created: [], closed: []) != key, "a new day")
        #expect(NowBrief.key(day: day, rows: [a], created: [1], closed: []) != key)
        var older = item(0, "ship OTA", eta: day.adding(days: -2).description)
        older.start = t0.addingTimeInterval(-3600)
        var merged = a
        merged.open.insert(older, at: 0)
        #expect(merged.lead.id == 1)
        var earlier = merged
        earlier.open[0].fields["eta"] = day.adding(days: -3).description
        #expect(
            NowBrief.key(day: day, rows: [earlier], created: [], closed: [])
                != NowBrief.key(day: day, rows: [merged], created: [], closed: []),
            "the row's due comes from any of its items, not only the lead")
    }

    @Test func aSavedNowBriefDecodes() throws {
        let brief = NowBrief(
            at: t0, key: "k", headline: "Quiet.",
            lines: [.init(kind: .happened, basis: .seen, text: "Done.", cites: [1])], run: nil, dropped: 0)
        let data = try JSONEncoder().encode(brief)
        #expect(try JSONDecoder().decode(NowBrief.self, from: data) == brief)
    }
}
