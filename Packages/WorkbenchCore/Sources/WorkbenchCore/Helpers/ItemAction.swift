import Foundation

public enum ItemAction: Sendable, Hashable {
    case done(outcome: String)
    case notRelevant
    case wrong
    case snooze(until: WorkDay)
}

extension HelperSpec.Lifecycle {
    public func doneOutcome(of item: Item) -> String {
        let resolves = item[field] == "blocker" && outcomes.contains("resolved")
        return resolves ? "resolved" : outcomes.first ?? "kept"
    }

    public func opens(_ item: Item) -> Bool {
        !open.isEmpty && (open.contains(item[field]) || item.forYou != .fyi)
    }

    public func closing(_ items: [Item]) -> [ItemAction: [Int64]] {
        var plan: [ItemAction: [Int64]] = [:]
        for item in items where item.closed == nil && opens(item) {
            guard let id = item.id else { continue }
            plan[.done(outcome: doneOutcome(of: item)), default: []].append(id)
        }
        return plan
    }
}
