import Foundation
import GRDB

public struct GitLabEntry: Sendable, Equatable {
    public var id: Int64
    public var reason: String
    public var title: String
    public var reference: String
    public var project: String
    public var author: String
    public var url: String
    public var body: String
    public var createdAt: Date

    public init(
        id: Int64, reason: String, title: String, reference: String, project: String, author: String, url: String,
        body: String, createdAt: Date
    ) {
        self.id = id
        self.reason = reason
        self.title = title
        self.reference = reference
        self.project = project
        self.author = author
        self.url = url
        self.body = body
        self.createdAt = createdAt
    }
}

public enum GitLabTodos {
    public static let task = "gitlab.todos"
    public static let folderField = "folder"
    public static let lifecycle = HelperSpec.Lifecycle(field: "kind", open: ["todo"], outcomes: ["done", "dropped"])
    static let quoteLimit = 500

    static func scope(_ folder: String, _ id: Int64) -> String { "\(folder):\(id)" }

    static func target(_ entry: GitLabEntry, folder: String) -> String {
        target(url: entry.url, scope: scope(folder, entry.id))
    }

    static func target(_ item: Item) -> String { target(url: item["url"], scope: item.scope) }

    private static func target(url: String, scope: String) -> String {
        let page = url.prefix { $0 != "#" }
        return page.isEmpty ? scope : String(page)
    }
}

extension Store {
    @discardableResult
    public func syncGitLab(_ entries: [GitLabEntry], folder: String, grant: CaptureGrant) throws -> (
        added: Int, closed: Int
    ) {
        try check(grant, kind: .gitlab)
        let now = clock()
        let open = try queries.openItems(of: GitLabTodos.task, lifecycle: GitLabTodos.lifecycle).filter {
            $0[GitLabTodos.folderField] == folder
        }
        let items = try writer.read { db in
            try db.fetch(
                "item", "SELECT \(Queries.itemColumns) FROM \(Queries.itemRows) WHERE task = ?", [GitLabTodos.task],
                as: Item.init(row:))
        }
        let known = Set(items.map(\.scope))
        var dealtWith: [String: Date] = [:]
        for item in items where item[GitLabTodos.folderField] == folder {
            let target = GitLabTodos.target(item)
            dealtWith[target] = max(dealtWith[target] ?? .distantPast, item.closed?.at ?? .distantFuture)
        }
        var fresh: [GitLabEntry] = []
        for entry in entries where !known.contains(GitLabTodos.scope(folder, entry.id)) {
            let target = GitLabTodos.target(entry, folder: folder)
            guard entry.createdAt > dealtWith[target, default: .distantPast] else { continue }
            fresh.append(entry)
            dealtWith[target] = .distantFuture
        }
        let run =
            try fresh.isEmpty
            ? nil
            : startGitLabRun(
                GitLabTodos.task,
                input: fresh.map { "\($0.reason): \($0.title) \($0.reference) — \($0.author), \($0.project)" })
        let pending = Set(entries.map { GitLabTodos.target($0, folder: folder) })
        return try writer.write { db in
            for entry in fresh {
                let fields = [
                    "kind": "todo", "asks": "you", "stance": "said", "person": entry.author, "project": entry.project,
                    "text": [entry.title, entry.reference].filter { !$0.isEmpty }.joined(separator: " "),
                    "reason": entry.reason, "url": entry.url, GitLabTodos.folderField: folder,
                ]
                let quote = String(
                    (entry.body.cleaned ?? entry.title.cleaned ?? entry.reason).prefix(GitLabTodos.quoteLimit))
                _ = try Self.insertItem(
                    db, task: GitLabTodos.task, run: run, day: WorkDay(containing: entry.createdAt),
                    scope: GitLabTodos.scope(folder, entry.id), source: .gitlab, cite: (0, 0),
                    span: (entry.createdAt, entry.createdAt), fields: fields, quote: quote, at: now)
            }
            var closed = 0
            var kept: Set<String> = []
            for item in open.sorted(by: { ($0.id ?? 0) < ($1.id ?? 0) }) {
                guard let id = item.id else { continue }
                let target = GitLabTodos.target(item)
                if pending.contains(target), kept.insert(target).inserted { continue }
                try addEvent(
                    db, item: id, kind: "close", outcome: pending.contains(target) ? "dropped" : "done", at: now)
                closed += 1
            }
            return (fresh.count, closed)
        }
    }

    func startGitLabRun(_ task: String, input lines: [String]) throws -> RunID {
        let input = lines.joined(separator: "\n")
        let run = try beginRun(task: task, model: "gitlab", prompt: "", input: input, kinds: [.gitlab])
        try finishRun(run, model: "gitlab", usage: Usage(), reply: nil, error: nil)
        return run
    }
}
