import CaptureService
import Foundation
import Testing
import WorkbenchCore

@testable import WorkbenchUI

private struct Costing: StructuredModel {
    let cost: Double
    let fails: Bool
    var name: String { "claude" }

    func generate<T: Decodable & Sendable>(_ type: T.Type, schema: JSONSchema, instructions: String, input: String)
        async throws -> ModelAnswer<T>
    {
        if fails { throw URLError(.timedOut) }
        return ModelAnswer(
            value: try JSONDecoder().decode(T.self, from: Data("{}".utf8)), model: "m", usage: Usage(costUSD: cost),
            reply: "{}")
    }
}

nonisolated private struct Empty: Decodable, Sendable {}

@Suite struct RefreshCostTests {
    private let noon: Date = {
        Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_790_000_000))!
    }()

    private func runs(_ calls: [(task: String, cost: Double, daysAgo: Int)], failing: Bool = false) async throws
        -> [Run]
    {
        let clock = TestClock(noon)
        let store = try scratchStore(clock: { clock.now })
        for call in calls {
            clock.set(noon.addingTimeInterval(Double(-call.daysAgo) * 86_400))
            _ = try? await RecordedModel(Costing(cost: call.cost, fails: failing), store: store).generate(
                Empty.self, schema: .object([]), task: call.task, instructions: "", input: "x", holding: [])
        }
        return try store.queries.runs()
    }

    @Test func theEstimateIsEachReadersAverageRunCostTimesRefreshesPerDay() async throws {
        let runs = try await runs([("a", 0.20, 1), ("a", 0.40, 2), ("b", 0.10, 3)])
        let cost = try #require(
            RefreshCost.perDay(runs: runs, readers: ["a", "b"], settings: RefreshSettings(interval: .hour), now: noon))
        #expect(abs(cost - (0.30 + 0.10) * 13) < 1e-9)
    }

    @Test func runsOlderThanAWeekAndOtherTasksDoNotCount() async throws {
        let runs = try await runs([("a", 0.20, 1), ("a", 9, 8), ("c", 5, 1)])
        let cost = try #require(
            RefreshCost.perDay(
                runs: runs, readers: ["a", "b"], settings: RefreshSettings(interval: .sixHours), now: noon))
        #expect(abs(cost - 0.20 * 3) < 1e-9)
    }

    @Test func noHistoryOrManualGivesNoEstimate() async throws {
        let recorded = try await runs([("a", 0.20, 1)])
        #expect(RefreshCost.perDay(runs: recorded, readers: ["b"], settings: RefreshSettings(), now: noon) == nil)
        #expect(
            RefreshCost.perDay(runs: recorded, readers: ["a"], settings: RefreshSettings(interval: .manual), now: noon)
                == nil)
        let failed = try await runs([("a", 0.20, 1)], failing: true)
        #expect(RefreshCost.perDay(runs: failed, readers: ["a"], settings: RefreshSettings(), now: noon) == nil)
    }

    @Test func theEstimateCountsEveryReaderOnRefreshPlusTheSummariesAndTheNowCard() throws {
        let store = try scratchStore()
        try store.seedMachines(MachineTemplate.seeded.map { ($0.spec, $0.name) })
        let crew = Crew(
            store: store, capture: try CaptureService(store: store), founder: { "Kabir" }, notifier: FakeNotifier())
        let tasks = RefreshCost.tasks(of: crew.machines)
        let watched = crew.machines.filter(\.watch.isOn).map(\.spec.task)
        #expect(!watched.isEmpty && tasks == watched + [Summarizer.task, Briefer.task])
    }
}
