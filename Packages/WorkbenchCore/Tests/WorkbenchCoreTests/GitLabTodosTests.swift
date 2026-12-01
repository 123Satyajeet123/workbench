import Foundation
import Testing

@testable import WorkbenchCore

struct GitLabTodosTests {
    private func entry(_ id: Int64, _ reason: String = "Review requested") -> GitLabEntry {
        GitLabEntry(
            id: id, reason: reason, title: "Fix login timeout", reference: "!42", project: "Hizen / app",
            author: "Asha Rao", url: "https://git.hizen.example/app/-/merge_requests/42",
            body: "Can you review the timeout fix?", createdAt: t0)
    }

    private func open(_ store: Store) throws -> [Item] {
        try store.queries.openItems(of: GitLabTodos.task, lifecycle: GitLabTodos.lifecycle)
    }

    @Test func pendingToDosBecomeOpenItemsForYouOnceAndCloseWhenGitLabDropsThem() throws {
        let store = try makeStore()
        let first = try store.syncGitLab([entry(1), entry(2, "Mentioned you")], folder: "hizen", grant: grant(.gitlab))
        #expect(first.added == 2 && first.closed == 0)
        let item = try #require(try open(store).first)
        #expect(item["text"] == "Fix login timeout !42" && item["reason"] == "Review requested")
        #expect(item["asks"] == "you" && item["person"] == "Asha Rao" && item["project"] == "Hizen / app")
        #expect(item["url"] == "https://git.hizen.example/app/-/merge_requests/42" && item["folder"] == "hizen")
        #expect(item.source == .gitlab && item.quote == "Can you review the timeout fix?")

        let again = try store.syncGitLab([entry(1), entry(2)], folder: "hizen", grant: grant(.gitlab))
        let stillOpen = try open(store)
        #expect(again.added == 0 && again.closed == 0 && stillOpen.count == 2, "no repeats")

        try store.syncGitLab([entry(9)], folder: "other", grant: grant(.gitlab))
        let later = try store.syncGitLab([entry(2)], folder: "hizen", grant: grant(.gitlab))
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

    @Test func gitLabNeedsItsOwnGrant() throws {
        let store = try makeStore()
        #expect(throws: (any Error).self) {
            try store.syncGitLab([entry(1)], folder: "hizen", grant: grant(.mail, label: "INBOX"))
        }
    }
}
