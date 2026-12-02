import Foundation

public struct ItemPair: Hashable, Codable, Sendable {
    public let low: Int64
    public let high: Int64

    public init(_ a: Int64, _ b: Int64) {
        low = min(a, b)
        high = max(a, b)
    }
}

public enum TaskMerge {
    static let stopWords: Set<String> = [
        "the", "a", "an", "to", "for", "of", "and", "on", "in", "with", "please", "will", "i", "you", "we", "is", "it",
        "be", "me", "my", "our", "us", "at", "by", "this", "that", "can", "should", "would",
    ]

    public static func words(_ text: String) -> Set<String> {
        Set(
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
                .filter { !stopWords.contains($0) })
    }

    public static func isSimilar(_ a: String, _ b: String) -> Bool {
        let first = words(a)
        let second = words(b)
        let shared = first.intersection(second).count
        guard shared >= 2 else { return false }
        return Double(shared) / Double(min(first.count, second.count)) >= 0.6
    }

    public static func isSame(_ a: Item, _ b: Item, folder: (Item) -> String, notSame: Set<ItemPair>) -> Bool {
        guard a.task != b.task, folder(a) == folder(b) else { return false }
        if let first = a.id, let second = b.id, notSame.contains(ItemPair(first, second)) { return false }
        switch (a.dueDay, b.dueDay) {
        case (nil, nil): break
        case (let first?, let second?):
            guard abs(first.start.timeIntervalSince(second.start)) <= 86_400 * 1.5 else { return false }
        default: return false
        }
        let sharesPerson = !names(a["person"]).isDisjoint(with: names(b["person"]))
        let sharesProject = !a["project"].isEmpty && a["project"].lowercased() == b["project"].lowercased()
        guard sharesPerson || sharesProject else { return false }
        return isSimilar(text(a), text(b))
    }

    public static func groups(_ items: [Item], folder: (Item) -> String, notSame: Set<ItemPair>) -> [[Item]] {
        func same(_ a: Item, _ b: Item) -> Bool { isSame(a, b, folder: folder, notSame: notSame) }
        var groups: [[Item]] = []
        for item in items where item.closed == nil {
            let joining = groups.indices.filter { index in groups[index].contains { same($0, item) } }
            var merged = [item]
            var tasks: Set<String> = [item.task]
            var taken: [Int] = []
            for index in joining where tasks.isDisjoint(with: groups[index].map(\.task)) {
                merged += groups[index]
                tasks.formUnion(groups[index].map(\.task))
                taken.append(index)
            }
            guard let first = taken.first else {
                groups.append(merged)
                continue
            }
            groups[first] = merged
            for index in taken.dropFirst().reversed() { groups.remove(at: index) }
        }
        for item in items where item.closed != nil {
            if let index = groups.firstIndex(where: { group in
                !group.contains { $0.task == item.task } && group.contains { same($0, item) }
            }) {
                groups[index].append(item)
            } else {
                groups.append([item])
            }
        }
        return groups.map { $0.sorted { ($0.id ?? 0) < ($1.id ?? 0) } }
    }

    static func text(_ item: Item) -> String { item["text"].cleaned ?? item.quote }

    private static func names(_ field: String) -> Set<String> {
        Set(field.split(separator: ",").compactMap { String($0).cleaned?.lowercased() })
    }
}
