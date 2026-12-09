import Foundation
import Observation
import WorkbenchCore

@Observable
final class Refresher {
    static let lastKey = StateKey<Date>.moment("refresh.last")

    private(set) var isRefreshing = false
    private(set) var lastRefreshed: Date?
    var settings = RefreshSettings() {
        didSet { problems.attempt("save the refresh setting") { try RefreshSettings.key.save(settings, to: store) } }
    }
    var nextRefresh: Date? { settings.nextRun(after: lastRefreshed, now: store.clock()) }
    let problems = ProblemSlot()
    @ObservationIgnored var onRefreshed: () async -> Void = {}

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let readers: () -> [HelperModel]
    @ObservationIgnored private let sync: () async -> Void
    @ObservationIgnored private let meetings: () async -> Void
    @ObservationIgnored private let ticker = Ticker()

    convenience init(store: Store, crew: Crew, gitlab: GitLabModel?, today: TodayModel) {
        self.init(
            store: store, readers: { crew.machines }, sync: { await gitlab?.sync() },
            meetings: {
                await today.refreshMeetings()
                today.refresh()
            })
    }

    init(
        store: Store, readers: @escaping () -> [HelperModel], sync: @escaping () async -> Void,
        meetings: @escaping () async -> Void
    ) {
        self.store = store
        self.readers = readers
        self.sync = sync
        self.meetings = meetings
        problems.attempt("read the refresh setting") {
            settings = try RefreshSettings.key.load(from: store) ?? RefreshSettings()
            lastRefreshed = try Self.lastKey.load(from: store)
        }
    }

    func start() {
        ticker.start(waitingFirst: true) { [weak self] in await self?.tick() }
    }

    func stop() { ticker.stop() }

    func tick() async {
        guard settings.isDue(at: store.clock(), lastRefreshed: lastRefreshed) else { return }
        await refresh()
    }

    @discardableResult
    func refresh() async -> Bool {
        guard !isRefreshing else { return false }
        isRefreshing = true
        defer { isRefreshing = false }
        for reader in readers() { await reader.readOnRefresh() }
        await sync()
        await meetings()
        await onRefreshed()
        let now = store.clock()
        lastRefreshed = now
        problems.attempt("save the refresh time") { try Self.lastKey.save(now, to: store) }
        return true
    }
}
