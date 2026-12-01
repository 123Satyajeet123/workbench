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
        let known = Set(
            try writer.read { db in
                try String.fetchAll(db, sql: "SELECT scope FROM item WHERE task = ?", arguments: [GitLabTodos.task])
            })
        let fresh = entries.filter { !known.contains(GitLabTodos.scope(folder, $0.id)) }
        let run =
            try fresh.isEmpty
            ? nil
            : startGitLabRun(
                GitLabTodos.task,
                input: fresh.map { "\($0.reason): \($0.title) \($0.reference) — \($0.author), \($0.project)" })
        let pending = Set(entries.map { GitLabTodos.scope(folder, $0.id) })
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
            for item in open where !pending.contains(item.scope) {
                guard let id = item.id else { continue }
                try addEvent(db, item: id, kind: "close", outcome: "done", at: now)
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
