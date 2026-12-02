import Foundation
import GRDB

public enum MyTasks {
    public static let task = "you.tasks"
    public static let lifecycle = HelperSpec.Lifecycle(
        field: "kind", open: ["commitment"], outcomes: ["done", "dropped"])
    public static let folderField = "folder"
}

public struct QuickTask: Equatable, Sendable {
    public var text: String
    public var due: WorkDay?
    public var at: String?

    public init(text: String, due: WorkDay?, at: String?) {
        self.text = text
        self.due = due
        self.at = at
    }

    public static func parse(_ input: String, now: Date, calendar: Calendar = .current) -> QuickTask {
        let today = WorkDay(containing: now, calendar: calendar)
        var words = input.split(whereSeparator: \.isWhitespace).map(String.init)
        let at = takeTime(from: &words)
        var due = takeDay(from: &words, today: today, now: now, calendar: calendar)
        if due == nil, at != nil { due = today }
        return QuickTask(text: words.joined(separator: " "), due: due, at: at)
    }

    private static let linkers: Set<String> = ["at", "on", "by", "due", "this", "next"]
    private static let weekdays: [Int: Set<String>] = [
        0: ["sunday"], 1: ["monday", "mon"], 2: ["tuesday", "tue", "tues"], 3: ["wednesday", "wed"],
        4: ["thursday", "thu", "thur", "thurs"], 5: ["friday", "fri"], 6: ["saturday"],
    ]
    private static let months: [Set<String>] = [
        ["january", "jan"], ["february", "feb"], ["march", "mar"], ["april", "apr"], ["may"], ["june", "jun"],
        ["july", "jul"], ["august", "aug"], ["september", "sep", "sept"], ["october", "oct"], ["november", "nov"],
        ["december", "dec"],
    ]

    private static func word(_ words: [String], _ index: Int) -> String {
        guard words.indices.contains(index) else { return "" }
        return words[index].lowercased().trimmingCharacters(in: .punctuationCharacters)
    }

    private static func takeTime(from words: inout [String]) -> String? {
        for index in words.indices {
            let word = word(words, index)
            let next = Self.word(words, index + 1)
            if let time = time(word, suffix: nil) {
                remove(index...index, linkerBefore: index, from: &words)
                return time
            }
            if ["am", "pm"].contains(next), let time = time(word, suffix: next) {
                remove(index...(index + 1), linkerBefore: index, from: &words)
                return time
            }
        }
        return nil
    }

    private static func time(_ word: String, suffix: String?) -> String? {
        guard let match = (word + (suffix ?? "")).wholeMatch(of: #/(\d{1,2})(?::(\d{2}))?(am|pm)?/#),
            let hour = Int(match.1)
        else { return nil }
        let minute = match.2.flatMap { Int($0) } ?? 0
        guard minute < 60 else { return nil }
        switch match.3 {
        case "am"?:
            guard (1...12).contains(hour) else { return nil }
            return String(format: "%02d:%02d", hour % 12, minute)
        case "pm"?:
            guard (1...12).contains(hour) else { return nil }
            return String(format: "%02d:%02d", hour % 12 + 12, minute)
        default:
            guard match.2 != nil, hour < 24 else { return nil }
            return String(format: "%02d:%02d", hour, minute)
        }
    }

    private static func takeDay(from words: inout [String], today: WorkDay, now: Date, calendar: Calendar)
        -> WorkDay?
    {
        for index in words.indices {
            let word = word(words, index)
            let next = Self.word(words, index + 1)
            let afterNext = Self.word(words, index + 2)
            if ["today", "tonight"].contains(word) {
                remove(index...index, linkerBefore: index, from: &words)
                return today
            }
            if ["tomorrow", "tmrw", "tmr"].contains(word) {
                remove(index...index, linkerBefore: index, from: &words)
                return today.adding(days: 1)
            }
            if let weekday = weekdays.first(where: { $0.value.contains(word) })?.key {
                let current = calendar.component(.weekday, from: today.start) - 1
                let ahead = (weekday - current + 7) % 7
                remove(index...index, linkerBefore: index, from: &words)
                return today.adding(days: ahead == 0 ? 7 : ahead)
            }
            if word == "in", let count = Int(next), ["day", "days"].contains(afterNext) {
                remove(index...(index + 2), linkerBefore: index, from: &words)
                return today.adding(days: count)
            }
            if let dayNumber = Int(word), let month = month(next),
                let day = date(day: dayNumber, month: month, today: today, calendar: calendar)
            {
                remove(index...(index + 1), linkerBefore: index, from: &words)
                return day
            }
            if let month = month(word), let dayNumber = Int(next),
                let day = date(day: dayNumber, month: month, today: today, calendar: calendar)
            {
                remove(index...(index + 1), linkerBefore: index, from: &words)
                return day
            }
        }
        return nil
    }

    private static func month(_ word: String) -> Int? {
        months.firstIndex { $0.contains(word) }.map { $0 + 1 }
    }

    private static func date(day: Int, month: Int, today: WorkDay, calendar: Calendar) -> WorkDay? {
        let year = calendar.component(.year, from: today.start)
        for candidate in [year, year + 1] {
            guard let noon = calendar.date(from: DateComponents(year: candidate, month: month, day: day, hour: 12)),
                calendar.component(.day, from: noon) == day
            else { return nil }
            let found = WorkDay(containing: noon, calendar: calendar)
            if found >= today { return found }
        }
        return nil
    }

    private static func remove(_ range: ClosedRange<Int>, linkerBefore index: Int, from words: inout [String]) {
        words.removeSubrange(range)
        if index > 0, linkers.contains(word(words, index - 1)) { words.remove(at: index - 1) }
    }
}

extension Store {
    @discardableResult
    public func addTask(_ task: QuickTask, folder: String?) throws -> Int64? {
        guard let text = task.text.cleaned else { return nil }
        let now = clock()
        var fields = ["kind": "commitment", "asks": "you", "stance": "said", "text": text]
        fields["eta"] = task.due?.description
        fields["at"] = task.at
        fields[MyTasks.folderField] = folder
        return try writer.write { db in
            try Self.insertItem(
                db, task: MyTasks.task, run: nil, day: WorkDay(containing: now), scope: "", source: .typed,
                cite: (0, 0), span: (now, now), fields: fields, quote: text, at: now)
        }
    }

    public func deleteTask(_ id: Int64) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM item WHERE id = ? AND task = ?", arguments: [id, MyTasks.task])
        }
    }

    public func moveTask(_ id: Int64, toFolder folder: String?) throws {
        try writer.write { db in
            guard
                let text = try String.fetchOne(
                    db, sql: "SELECT fields FROM item WHERE id = ? AND task = ?", arguments: [id, MyTasks.task])
            else { return }
            var fields = try JSONDecoder().decode([String: String].self, from: Data(text.utf8))
            fields[MyTasks.folderField] = folder
            try db.execute(sql: "UPDATE item SET fields = ? WHERE id = ?", arguments: [try Coding.json(fields), id])
        }
    }
}

extension Queries {
    public func openMyTasks() throws -> [Item] {
        try openItems(of: MyTasks.task, lifecycle: MyTasks.lifecycle)
    }
}
