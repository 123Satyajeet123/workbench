import CaptureService
import Foundation
import Testing
import WorkbenchCore

@testable import WorkbenchUI

@Suite struct MorningBriefTests {
    private let morning = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 8))!

    private final class Setup {
        let clock: TestClock
        let store: Store
        let model: KeyedModel
        let mochi: MochiModel
        let today: TodayModel
        let refresher: Refresher
        let notifier = FakeNotifier()
        let reminders: Reminders
        var refreshes = 0

        init(
            at start: Date,
            headline: String =
                #"{"headline":"Ravi waits on you for the deck.","lines":[{"kind":"ask","basis":"seen","text":"Ravi waits on the deck.","cites":[1]}]}"#
        ) throws {
            clock = TestClock(start)
            let clock = clock
            store = try scratchStore(clock: { clock.now })
            try store.seedMachines(MachineTemplate.seeded.map { ($0.spec, $0.name) })
            let crew = Crew(
                store: store, capture: try CaptureService(store: store), founder: { "" }, notifier: FakeNotifier())
            model = KeyedModel(["Write where things stand now": headline])
            let (store, model) = (store, model)
            mochi = MochiModel(store: store, crew: crew, makeModel: { _ in RecordedModel(model, store: store) })
            today = TodayModel(store: store, crew: crew)
            refresher = Refresher(store: store, readers: { [] }, sync: {}, meetings: {})
            reminders = Reminders(
                store: store, review: ReviewModel(store: store, crew: crew), mochi: mochi, refresher: refresher,
                notifier: notifier)
            refresher.onRefreshed = { [unowned self] in
                refreshes += 1
                today.refresh()
                await mochi.updateNow(from: today)
            }
            #expect(today.addTask("send Ravi the deck", folder: nil))
        }
    }

    @Test func atNineItRefreshesWhenStaleThenPostsTheNowHeadlineOnce() async throws {
        let s = try Setup(at: morning.addingTimeInterval(2 * 3600))
        await s.reminders.tick()
        #expect(s.refreshes == 0 && s.notifier.posted.isEmpty, "off by default")

        await s.reminders.setMorningBrief(on: true)
        s.clock.set(morning)
        await s.reminders.tick()
        #expect(s.refreshes == 0, "not before nine")

        s.clock.set(morning.addingTimeInterval(90 * 60))
        await s.reminders.tick()
        #expect(s.refreshes == 1)
        #expect(s.notifier.posted.map(\.body) == ["Ravi waits on you for the deck."])
        #expect(s.notifier.posted.map(\.page) == [.mochi], "a click opens Mochi")
        await s.reminders.tick()
        #expect(s.refreshes == 1 && s.notifier.posted.count == 1, "once a morning")
    }

    @Test func aRefreshRunningAtNineDelaysTheMorningSummaryInsteadOfLosingIt() async throws {
        let s = try Setup(at: morning.addingTimeInterval(90 * 60))
        await s.reminders.setMorningBrief(on: true)
        let finish = s.refresher.onRefreshed
        s.refresher.onRefreshed = {
            await s.reminders.tick()
            await finish()
        }
        await s.refresher.refresh()
        #expect(s.notifier.posted.isEmpty, "the refresh is still writing Now")
        s.refresher.onRefreshed = finish
        await s.reminders.tick()
        #expect(s.refreshes == 1 && s.notifier.posted.map(\.body) == ["Ravi waits on you for the deck."])
    }

    @Test func aRecentRefreshIsNotRunAgainForTheMorningSummary() async throws {
        let s = try Setup(at: morning.addingTimeInterval(90 * 60))
        await s.refresher.refresh()
        s.clock.set(morning.addingTimeInterval(100 * 60))
        await s.reminders.setMorningBrief(on: true)
        await s.reminders.tick()
        #expect(s.refreshes == 1 && s.notifier.posted.count == 1)
    }

    @Test func whenTheWindowStartsAtElevenTheMorningSummaryWaitsUntilEleven() async throws {
        let s = try Setup(at: morning.addingTimeInterval(2 * 3600))
        #expect(s.reminders.morningHour == 9)
        s.refresher.settings.fromHour = 11
        #expect(s.reminders.morningHour == 11, "Settings shows the hour it really comes")
        await s.reminders.setMorningBrief(on: true)
        await s.reminders.tick()
        #expect(s.refreshes == 0 && s.notifier.posted.isEmpty, "10:00 is before the window")
        s.clock.set(morning.addingTimeInterval(3 * 3600))
        await s.reminders.tick()
        #expect(s.refreshes == 1 && s.notifier.posted.count == 1)
    }

    @Test func underManualItPostsTodaysHeadlineWithoutRefreshingOrSkips() async throws {
        let s = try Setup(at: morning.addingTimeInterval(-86_400 + 3600))
        s.refresher.settings.interval = .manual
        await s.refresher.refresh()
        #expect(s.refreshes == 1)
        s.clock.set(morning.addingTimeInterval(90 * 60))
        await s.reminders.setMorningBrief(on: true)
        await s.reminders.tick()
        #expect(s.refreshes == 1 && s.notifier.posted.isEmpty, "yesterday's headline is not posted")

        let fresh = try Setup(at: morning.addingTimeInterval(60 * 60))
        fresh.refresher.settings.interval = .manual
        await fresh.refresher.refresh()
        fresh.clock.set(morning.addingTimeInterval(90 * 60))
        await fresh.reminders.setMorningBrief(on: true)
        await fresh.reminders.tick()
        #expect(fresh.refreshes == 1, "manual: no refresh of its own")
        #expect(fresh.notifier.posted.map(\.body) == ["Ravi waits on you for the deck."])
    }

    @Test func aQuietNowPostsNothing() async throws {
        let s = try Setup(
            at: morning.addingTimeInterval(90 * 60),
            headline:
                #"{"headline":"Quiet.","lines":[{"kind":"happened","basis":"seen","text":"Asha shipped.","cites":[1]}]}"#
        )
        await s.reminders.setMorningBrief(on: true)
        await s.reminders.tick()
        #expect(s.refreshes == 1 && s.mochi.now?.isQuiet == true && s.notifier.posted.isEmpty)
    }
}
