import CaptureService
import Foundation
import Synchronization
import Testing
import WorkbenchCore

@testable import WorkbenchUI

@Suite struct RefresherTests {
    private let noon: Date = {
        Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_790_000_000))!
    }()

    private static let blocker =
        #"{"items":[{"person":"Asha","project":"Login","kind":"blocker","text":"Waiting for keys","eta":"","at":"","asks":"fyi","stance":"said","cite":11,"quote":"login API done"}],"closes":[]}"#

    private final class Setup {
        let store: Store
        let clock: TestClock
        let container: URL
        let model: KeyedModel
        let notifier = FakeNotifier()
        var readers: [HelperModel] = []
        var log: [String] = []

        init(noon: Date) throws {
            clock = TestClock(noon)
            let clock = clock
            store = try scratchStore(clock: { clock.now })
            container = try whatsApp(at: noon)
            model = KeyedModel(["team ledger": RefresherTests.blocker])
        }

        @discardableResult
        func reader(_ name: String, watching: Bool = true, model: KeyedModel? = nil) throws -> HelperModel {
            let machine = try store.createMachine(from: .team, name: name)
            let source = try WhatsAppSource(
                store: store, capture: try CaptureService(store: store), task: machine.task, founder: { "Kabir" },
                container: container)
            try source.loadGroups()
            try source.choose(try #require(source.groups.first))
            let model = model ?? self.model
            let helper = HelperModel(
                machine: machine, source: source, store: store,
                makeModel: { [store] _ in RecordedModel(model, store: store) }, notifier: notifier)
            helper.watch = WatchSchedule(isOn: watching)
            readers.append(helper)
            return helper
        }

        func refresher() -> Refresher {
            let refresher = Refresher(
                store: store, readers: { [unowned self] in readers },
                sync: { [unowned self] in log.append("gitlab after \(model.calls.withLock { $0 }) reads") },
                meetings: { [unowned self] in log.append("meetings") })
            refresher.onRefreshed = { [unowned self] in log.append("now") }
            return refresher
        }
    }

    @Test func aDueTickReadsEachSwitchedOnReaderThenGitLabThenCalendarThenNow() async throws {
        let s = try Setup(noon: noon)
        try s.reader("Pip")
        try s.reader("Off", watching: false)
        let refresher = s.refresher()
        await refresher.tick()
        #expect(s.log == ["gitlab after 1 reads", "meetings", "now"])
        #expect(s.model.calls.withLock { $0 } == 1, "the reader that is off is not read")
        #expect(refresher.lastRefreshed == noon && !refresher.isRefreshing)
    }

    @Test func aTickInsideTheIntervalOrOutsideTheHoursDoesNothingButRefreshAlwaysRuns() async throws {
        let s = try Setup(noon: noon)
        let refresher = s.refresher()
        await refresher.tick()
        await refresher.tick()
        #expect(s.log.filter { $0 == "now" }.count == 1, "not again within the hour")
        s.clock.set(Calendar.current.date(bySettingHour: 23, minute: 0, second: 0, of: noon)!)
        await refresher.tick()
        #expect(s.log.filter { $0 == "now" }.count == 1, "outside the hours")
        #expect(await refresher.refresh())
        #expect(s.log.filter { $0 == "now" }.count == 2, "⟳ works at any hour")
        refresher.settings.interval = .manual
        s.clock.set(noon.addingTimeInterval(86_400))
        await refresher.tick()
        #expect(s.log.filter { $0 == "now" }.count == 2 && refresher.nextRefresh == nil, "manual only never ticks")
        #expect(await refresher.refresh())
    }

    @Test func aSecondRefreshWhileOneRunsReturnsFalseAndCallsNoModel() async throws {
        let s = try Setup(noon: noon)
        try s.reader("Pip")
        var second: Bool?
        let refresher = Refresher(
            store: s.store, readers: { s.readers }, sync: {}, meetings: {})
        refresher.onRefreshed = { second = await refresher.refresh() }
        #expect(await refresher.refresh())
        #expect(second == false)
        #expect(s.model.calls.withLock { $0 } == 1)
    }

    @Test func aFailingReaderDoesNotStopTheOthersAndTheTimeIsStillSaved() async throws {
        let s = try Setup(noon: noon)
        let broken = try s.reader("Broken", model: KeyedModel(["team ledger": "not json"]))
        let pip = try s.reader("Pip")
        let refresher = s.refresher()
        #expect(await refresher.refresh())
        #expect(broken.problem != nil && pip.items.count == 1)
        #expect(s.log == ["gitlab after 1 reads", "meetings", "now"])
        #expect(try Refresher.lastKey.load(from: s.store) == noon)
    }

    @Test func theFirstRefreshAfterMidnightReadsTheNewDay() async throws {
        let s = try Setup(noon: noon)
        try s.reader("Pip")
        let refresher = s.refresher()
        await refresher.refresh()
        let tomorrow = Calendar.current.date(
            bySettingHour: 10, minute: 0, second: 0, of: noon.addingTimeInterval(86_400))!
        s.clock.set(tomorrow)
        try addMessage(40, "keys arrived", at: tomorrow, to: s.container)
        await refresher.tick()
        let input = try #require(s.model.inputs.withLock { $0.last })
        #expect(s.model.calls.withLock { $0 } == 2)
        #expect(input.contains("Work day: \(WorkDay(containing: tomorrow))") && input.contains("keys arrived"))
    }

    @Test func lastRefreshedAndTheSettingsSurviveARestart() async throws {
        let s = try Setup(noon: noon)
        let first = s.refresher()
        first.settings = RefreshSettings(interval: .threeHours, fromHour: 8, untilHour: 20)
        await first.refresh()
        let again = s.refresher()
        #expect(again.lastRefreshed == noon)
        #expect(again.settings == RefreshSettings(interval: .threeHours, fromHour: 8, untilHour: 20))
        #expect(again.nextRefresh == noon.addingTimeInterval(3 * 3600))
    }

    @Test func refreshingThroughTheDayAlertsOnlyForNewBlockers() async throws {
        let s = try Setup(noon: noon)
        try s.reader("Pip")
        let refresher = s.refresher()
        await refresher.tick()
        #expect(s.notifier.posted.map(\.body) == ["Asha: Waiting for keys"])
        s.clock.set(noon.addingTimeInterval(3600))
        await refresher.tick()
        #expect(s.notifier.posted.count == 1, "nothing new, no alert")
        s.clock.set(Calendar.current.date(bySettingHour: 23, minute: 0, second: 0, of: noon)!)
        try addMessage(31, "still blocked", at: s.clock.now, to: s.container)
        await refresher.tick()
        #expect(s.model.calls.withLock { $0 } == 1, "outside the hours")
    }
}
