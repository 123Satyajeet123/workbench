import Foundation
import Testing

@testable import WorkbenchCore

struct GitLabTodosTests {
    private func entry(
        _ id: Int64, _ reason: String = "Review requested", on target: Int = 42, note: String = "",
        at created: Date = t0
    ) -> GitLabEntry {
        GitLabEntry(
            id: id, reason: reason, title: "Fix login timeout", reference: "!\(target)", project: "Hizen / app",
            author: "Asha Rao", url: "https://git.hizen.example/app/-/merge_requests/\(target)\(note)",
            body: "Can you review the timeout fix?", createdAt: created)
    }

    private func open(_ store: Store) throws -> [Item] {
        try store.queries.openItems(of: GitLabTodos.task, lifecycle: GitLabTodos.lifecycle)
    }

    @Test func pendingToDosBecomeOpenItemsForYouOnceAndCloseWhenGitLabDropsThem() throws {
        let store = try makeStore()
        let first = try store.syncGitLab(
            [entry(1), entry(2, "Mentioned you", on: 43)], folder: "hizen", grant: grant(.gitlab))
        #expect(first.added == 2 && first.closed == 0)
        let item = try #require(try open(store).first)
        #expect(item["text"] == "Fix login timeout !42" && item["reason"] == "Review requested")
        #expect(item["asks"] == "you" && item["person"] == "Asha Rao" && item["project"] == "Hizen / app")
        #expect(item["url"] == "https://git.hizen.example/app/-/merge_requests/42" && item["folder"] == "hizen")
        #expect(item.source == .gitlab && item.quote == "Can you review the timeout fix?")

        let again = try store.syncGitLab([entry(1), entry(2, on: 43)], folder: "hizen", grant: grant(.gitlab))
        let stillOpen = try open(store)
        #expect(again.added == 0 && again.closed == 0 && stillOpen.count == 2, "no repeats")

        try store.syncGitLab([entry(9)], folder: "other", grant: grant(.gitlab))
        let later = try store.syncGitLab([entry(2, on: 43)], folder: "hizen", grant: grant(.gitlab))
        #expect(later.closed == 1, "the to-do GitLab no longer lists is done")
        #expect(Set(try open(store).map(\.scope)) == ["hizen:2", "other:9"], "another folder's to-dos stay")
    }

    @Test func aToDoClosedInMochiIsNotAddedAgain() throws {
        let store = try makeStore()
        try store.syncGitLab([entry(1)], folder: "hizen", grant: grant(.gitlab))
        try store.close(item: try #require(try open(store).first?.id), as: "done")
        #expect(try store.syncGitLab([entry(1)], folder: "hizen", grant: grant(.gitlab)).added == 0)
        #expect(try open(store).isEmpty)
    }

    @Test func toDosOnOneMergeRequestAreOneTaskThatStaysDoneOnceYouCloseIt() throws {
        let store = try makeStore()
        let mentions = [entry(1), entry(2, "Asked you", note: "#note_7"), entry(3, "Mentioned you", note: "#note_9")]
        #expect(try store.syncGitLab(mentions, folder: "hizen", grant: grant(.gitlab)).added == 1)
        let task = try #require(try open(store).first)
        #expect(try open(store).count == 1 && task.scope == "hizen:1")

        #expect(try store.syncGitLab(Array(mentions.dropFirst()), folder: "hizen", grant: grant(.gitlab)).closed == 0)
        #expect(try open(store).map(\.id) == [task.id], "another mention still pending keeps the task open")

        try store.close(item: try #require(task.id), as: "done")
        #expect(try store.syncGitLab(mentions, folder: "hizen", grant: grant(.gitlab)).added == 0)
        #expect(try open(store).isEmpty, "older mentions do not bring it back")

        let asked = entry(4, "Asked you", note: "#note_12", at: t0.addingTimeInterval(86_400 * 3))
        #expect(try store.syncGitLab(mentions + [asked], folder: "hizen", grant: grant(.gitlab)).added == 1)
        #expect(try open(store).map(\.scope) == ["hizen:4"], "a new ask after you closed it is a new task")
    }

    @Test func extraOpenToDosOnOneMergeRequestFoldIntoTheFirst() throws {
        let store = try makeStore()
        try store.syncGitLab([entry(1)], folder: "hizen", grant: grant(.gitlab))
        try store.writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO item(task, run_id, day, scope, source, cite_first, cite_last, start_at, end_at, fields,
                        quote, created_at)
                    SELECT task, run_id, day, 'hizen:2', source, cite_first, cite_last, start_at, end_at, fields, quote,
                        created_at FROM item
                    """)
        }
        #expect(try open(store).count == 2)
        let result = try store.syncGitLab(
            [entry(1), entry(2, note: "#note_7")], folder: "hizen", grant: grant(.gitlab))
        #expect(try result.closed == 1 && open(store).map(\.scope) == ["hizen:1"])
    }

    @Test func gitLabNeedsItsOwnGrant() throws {
        let store = try makeStore()
        #expect(throws: (any Error).self) {
            try store.syncGitLab([entry(1)], folder: "hizen", grant: grant(.mail, label: "INBOX"))
        }
    }
}
