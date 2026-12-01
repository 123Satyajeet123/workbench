import Foundation
import GRDB

public struct GitLabMergeEntry: Sendable, Equatable {
    public enum End: Sendable { case merged, closed }

    public var reference: String
    public var title: String
    public var project: String
    public var url: String
    public var status: String
    public var isYourMove: Bool
    public var end: End?
    public var reviewers: [String]
    public var updatedAt: Date

    public init(
        reference: String, title: String, project: String, url: String, status: String, isYourMove: Bool,
        end: End? = nil, reviewers: [String] = [], updatedAt: Date
    ) {
        self.reference = reference
        self.title = title
        self.project = project
        self.url = url
        self.status = status
        self.isYourMove = isYourMove
        self.end = end
        self.reviewers = reviewers
        self.updatedAt = updatedAt
    }

    var shortReference: String { reference.firstIndex(of: "!").map { String(reference[$0...]) } ?? reference }

    var changing: [String: String] {
        ["asks": isYourMove ? "you" : "waiting", "reason": status, "person": reviewers.joined(separator: ", ")]
    }
}

public enum GitLabMergeRequests {
    public static let task = "gitlab.merge_requests"
    public static let lifecycle = GitLabTodos.lifecycle

    static func scope(_ folder: String, _ reference: String) -> String { "\(folder):\(reference)" }
}

extension Store {
    @discardableResult
    public func syncGitLabMergeRequests(_ entries: [GitLabMergeEntry], folder: String, grant: CaptureGrant) throws
        -> (added: Int, changed: Int, closed: Int)
    {
        try check(grant, kind: .gitlab)
        let now = clock()
        let task = GitLabMergeRequests.task
        let open = try queries.openItems(of: task, lifecycle: GitLabMergeRequests.lifecycle).filter {
            $0[GitLabTodos.folderField] == folder
        }
        let known = Set(
            try writer.read { db in
                try String.fetchAll(db, sql: "SELECT scope FROM item WHERE task = ?", arguments: [task])
            })
        let byScope = Dictionary(
            entries.map { (GitLabMergeRequests.scope(folder, $0.reference), $0) }, uniquingKeysWith: { a, _ in a })
        let fresh = entries.filter { $0.end == nil && !known.contains(GitLabMergeRequests.scope(folder, $0.reference)) }
        let run =
            try fresh.isEmpty
            ? nil : startGitLabRun(task, input: fresh.map { "\($0.status): \($0.title) \($0.reference)" })
        return try writer.write { db in
            for entry in fresh {
                let fields = entry.changing.merging([
                    "kind": "todo", "stance": "said", "project": entry.project,
                    "text": "\(entry.title) \(entry.shortReference)", "url": entry.url,
                    GitLabTodos.folderField: folder,
                ]) { a, _ in a }
                _ = try Self.insertItem(
                    db, task: task, run: run, day: WorkDay(containing: now),
                    scope: GitLabMergeRequests.scope(folder, entry.reference), source: .gitlab, cite: (0, 0),
                    span: (entry.updatedAt, entry.updatedAt), fields: fields, quote: entry.title, at: now)
            }
            var changed = 0
            var closed = 0
            for item in open {
                guard let id = item.id else { continue }
                let entry = byScope[item.scope]
                if let entry {
                    let fields = item.fields.merging(entry.changing) { _, new in new }
                    if fields != item.fields {
                        try db.execute(
                            sql: "UPDATE item SET fields = ? WHERE id = ?", arguments: [try Coding.json(fields), id])
                        changed += 1
                    }
                }
                guard entry == nil || entry?.end != nil else { continue }
                let outcome = entry?.end == .closed ? "dropped" : "done"
                try addEvent(db, item: id, kind: "close", outcome: outcome, at: now)
                closed += 1
            }
            return (fresh.count, changed, closed)
        }
    }
}
