import Foundation

public enum TaskBucket: CaseIterable, Sendable {
    case overdue, today, thisWeek, later, noDate, quiet

    public static let quietDays = 7

    public var title: String {
        switch self {
        case .overdue: "Overdue"
        case .today: "Today"
        case .thisWeek: "This week"
        case .later: "Later"
        case .noDate: "No date"
        case .quiet: "Gone quiet"
        }
    }
}

public struct TaskRow: Identifiable, Equatable, Sendable {
    public enum Reason: Int, Sendable, Equatable, Comparable {
        case alert, asks, promised, due, yours, waiting, watch

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public var open: [Item]
    public var closed: [Item]
    public var reason: Reason

    public var id: Int64 { (open + closed).compactMap(\.id).min() ?? 0 }
    public var due: WorkDay? { open.compactMap(\.dueDay).min() }
    public var lead: Item {
        let edited = open.filter { !$0.editedFields.isEmpty }
        return (edited.isEmpty ? open : edited).max { $0.start < $1.start } ?? open[0]
    }
    public var startsAt: Date? {
        open.filter { $0.dueDay == due }.compactMap(\.startsAt).min()
    }
    public var sources: [String] {
        var names: [String] = []
        for name in (open + closed).map(TaskLists.sourceName) where !names.contains(name) { names.append(name) }
        return names
    }
    public var closedIn: String? {
        closed.max { ($0.closed?.at ?? .distantPast) < ($1.closed?.at ?? .distantPast) }.map(TaskLists.sourceName)
    }

    var at: String {
        open.filter { $0.dueDay == due }.compactMap { $0["at"].cleaned }.min() ?? "24:00"
    }
    var newest: Date { open.map(\.start).max() ?? .distantPast }
}

public struct TaskSection: Equatable, Sendable {
    public var bucket: TaskBucket
    public var rows: [TaskRow]
}

public struct TaskList: Equatable, Sendable {
    public var sections: [TaskSection] = []
    public var waiting: [TaskRow] = []

    public init(sections: [TaskSection] = [], waiting: [TaskRow] = []) {
        self.sections = sections
        self.waiting = waiting
    }

    public var isEmpty: Bool { sections.isEmpty && waiting.isEmpty }

    public var dueNowCount: Int {
        sections.filter { $0.bucket == .overdue || $0.bucket == .today }.map(\.rows.count).reduce(0, +)
    }
}

public enum TaskLists {
    public static func make(
        _ candidates: [Item], findings: [Item], today: WorkDay, now: Date, folder: (Item) -> String,
        notSame: Set<ItemPair>
    ) -> TaskList {
        var mergeable: [Item] = []
        var rows: [TaskRow] = []
        var waiting: [TaskRow] = []
        for item in candidates where item.isListed(at: now) {
            switch reason(of: item, today: today) {
            case .asks?, .promised?, .due?: mergeable.append(item)
            case .yours? where item.closed == nil: rows.append(TaskRow(open: [item], closed: [], reason: .yours))
            case .waiting? where item.closed == nil: waiting.append(TaskRow(open: [item], closed: [], reason: .waiting))
            default: break
            }
        }
        for group in TaskMerge.groups(mergeable, folder: folder, notSame: notSame) {
            let open = group.filter { $0.closed == nil }
            guard let reason = open.compactMap({ Self.reason(of: $0, today: today) }).min() else { continue }
            rows.append(TaskRow(open: open, closed: group.filter { $0.closed != nil }, reason: reason))
        }
        for finding in findings where finding.closed == nil && finding.isListed(at: now) {
            switch finding["severity"] {
            case "act": rows.append(TaskRow(open: [finding], closed: [], reason: .alert))
            case "watch": waiting.append(TaskRow(open: [finding], closed: [], reason: .watch))
            default: break
            }
        }
        let byBucket = Dictionary(grouping: rows) { bucket(of: $0, today: today) }
        let sections = TaskBucket.allCases.compactMap { bucket in
            byBucket[bucket].map { TaskSection(bucket: bucket, rows: $0.sorted { inOrder($0, $1, today: today) }) }
        }
        return TaskList(
            sections: sections,
            waiting: waiting.sorted {
                ($0.due?.start ?? .distantFuture, $0.newest) < ($1.due?.start ?? .distantFuture, $1.newest)
            })
    }

    public static func sourceName(_ item: Item) -> String {
        if item.task == MyTasks.task { return "You" }
        switch item.source {
        case .whatsapp: return "WhatsApp"
        case .telegram: return "Telegram"
        case .mail: return "Mail"
        case .gitlab: return "GitLab"
        case .call: return "Call"
        case .typed: return "You"
        case .screen, .screenText: return "Screen"
        case .files: return "Files"
        case .calendar: return "Calendar"
        case .web: return "Web"
        }
    }

    static func reason(of item: Item, today: WorkDay) -> TaskRow.Reason? {
        if item.task == MyTasks.task { return .yours }
        switch item.forYou {
        case .asked: return .asks
        case .promised: return .promised
        case .waiting: return .waiting
        case .fyi: return item.dueDay != nil && item.editedFields.contains("eta") ? .due : nil
        }
    }

    private static func bucket(of row: TaskRow, today: WorkDay) -> TaskBucket {
        guard let due = row.due else {
            if row.reason == .alert { return .today }
            let isQuiet = row.reason != .yours && row.newest < today.adding(days: -TaskBucket.quietDays).start
            return isQuiet ? .quiet : .noDate
        }
        if due < today { return .overdue }
        if due == today { return .today }
        return due <= today.adding(days: 7) ? .thisWeek : .later
    }

    private static func inOrder(_ a: TaskRow, _ b: TaskRow, today: WorkDay) -> Bool {
        let day = { (row: TaskRow) in row.due?.start ?? (row.reason == .alert ? today.start : .distantFuture) }
        return (day(a), a.at, a.reason.rawValue, a.newest) < (day(b), b.at, b.reason.rawValue, b.newest)
    }
}
