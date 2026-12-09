import Foundation
import WorkbenchCore

enum RefreshCost {
    static let days = 7

    static func tasks(of machines: [HelperModel]) -> [String] {
        machines.filter(\.watch.isOn).map(\.spec.task) + [Summarizer.task, Briefer.task]
    }

    static func perDay(runs: [Run], readers: [String], settings: RefreshSettings, now: Date) -> Double? {
        guard settings.refreshesPerDay > 0 else { return nil }
        let since = now.addingTimeInterval(-Double(days) * 86_400)
        let averages = readers.compactMap { reader -> Double? in
            let costs = runs.filter { $0.task == reader && $0.outcome == .done && $0.startedAt >= since }
                .map(\.usage.costUSD)
            return costs.isEmpty ? nil : costs.reduce(0, +) / Double(costs.count)
        }
        return averages.isEmpty ? nil : averages.reduce(0, +) * Double(settings.refreshesPerDay)
    }
}
