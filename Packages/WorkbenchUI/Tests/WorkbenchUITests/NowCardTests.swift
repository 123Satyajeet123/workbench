import CaptureService
import Foundation
import Testing
import WorkbenchCore

@testable import WorkbenchUI

@Suite struct NowCardTests {
    private let noon: Date = {
        Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_790_000_000))!
    }()

    private struct Setup {
        let store: Store
        let crew: Crew
        let today: TodayModel
        let mochi: MochiModel
        let model: KeyedModel
        let clock: TestClock

        func row(_ title: String) throws -> TaskRow {
            try #require((today.all.rows + today.all.tasks.waiting).first { today.title(of: $0.lead) == title })
        }
    }

    private func setup() async throws -> Setup {
        let clock = TestClock(noon)
        let store = try scratchStore(clock: { clock.now })
        try store.seedMachines(MachineTemplate.seeded.map { ($0.spec, $0.name) })
        let crew = Crew(
            store: store, capture: try CaptureService(store: store), founder: { "Kabir" }, notifier: FakeNotifier())
        try await TodaySample.populate(store: store, crew: crew)
        let model = KeyedModel(["Write where things stand now": #"{"headline":"Asha waits on you.","lines":[]}"#])
        let mochi = MochiModel(store: store, crew: crew, makeModel: { _ in RecordedModel(model, store: store) })
        return Setup(
            store: store, crew: crew, today: TodayModel(store: store, crew: crew), mochi: mochi, model: model,
            clock: clock)
    }

    @Test func theNowBriefIsWrittenFromAllFoldersOpenTasksAndTodaysCloses() async throws {
        let s = try await setup()
        let hizen = try #require(s.crew.createFolder(named: "Hizen"))
        s.clock.set(noon.addingTimeInterval(-86_400))
        #expect(s.today.addTask("closed yesterday", folder: nil))
        s.today.markRowDone(try s.row("closed yesterday"))
        s.clock.set(noon)
        #expect(s.today.addTask("call Ravi", folder: hizen.id))
        #expect(s.today.addTask("send the deck", folder: nil))
        #expect(s.today.addTask("book the hall", folder: nil))
        s.today.markRowDone(try s.row("book the hall"))

        let now = try #require(await s.mochi.updateNow(from: s.today))
        let input = try #require(s.model.inputs.withLock { $0.last })
        let parts = input.components(separatedBy: "\nClosed today:\n")
        #expect(parts.count == 2)
        #expect(parts[0].contains("call Ravi") && parts[0].contains("send the deck"), "open tasks from every folder")
        #expect(parts[1].contains("book the hall") && !input.contains("closed yesterday"))
        #expect(now.headline == "Asha waits on you." && s.mochi.now == now && now.at == noon)
    }

    @Test func itIsRewrittenOnlyWhenItsKeyChanges() async throws {
        let s = try await setup()
        #expect(s.today.addTask("send the deck", folder: nil))
        await s.mochi.updateNow(from: s.today)
        s.today.refresh()
        await s.mochi.updateNow(from: s.today)
        #expect(s.model.calls.withLock { $0 } == 1, "nothing changed: no call")
        s.today.edit(
            try s.row("send the deck"),
            to: ItemEdit(text: "send the deck", due: WorkDay(containing: noon).adding(days: 2), at: nil),
            changing: ["eta"])
        await s.mochi.updateNow(from: s.today)
        #expect(s.model.calls.withLock { $0 } == 2, "a new due day: rewritten")
    }

    @Test func theFirstUpdateOfANewDayRewritesItEvenWhenNothingChanged() async throws {
        let s = try await setup()
        #expect(s.today.addTask("send the deck", folder: nil))
        await s.mochi.updateNow(from: s.today)
        s.clock.set(noon.addingTimeInterval(86_400))
        s.today.refresh()
        let next = try #require(await s.mochi.updateNow(from: s.today))
        #expect(s.model.calls.withLock { $0 } == 2 && next.at == noon.addingTimeInterval(86_400))
    }

    @Test func theTitleSaysWhenItWasRefreshedWithTheDateIfNotToday() {
        let time = noon.formatted(date: .omitted, time: .shortened)
        #expect(NowCard.title(lastRefreshed: nil, now: noon) == "Now · not refreshed yet")
        #expect(NowCard.title(lastRefreshed: noon, now: noon.addingTimeInterval(3600)) == "Now · refreshed \(time)")
        let yesterday = NowCard.title(lastRefreshed: noon, now: noon.addingTimeInterval(86_400))
        #expect(yesterday == "Now · refreshed \(noon.formatted(date: .abbreviated, time: .shortened))")
    }

    @Test func theNowBriefIsKeptAcrossARestart() async throws {
        let s = try await setup()
        let written = try #require(await s.mochi.updateNow(from: s.today))
        let again = MochiModel(store: s.store, crew: s.crew)
        #expect(again.now == written)
    }
}
