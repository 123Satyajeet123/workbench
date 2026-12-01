import Foundation
import Testing

@testable import WorkbenchCore

struct GitLabMergeRequestsTests {
    private func entry(
        _ iid: Int, _ status: String = "Waiting for approval", yourMove: Bool = false,
        end: GitLabMergeEntry.End? = nil
    ) -> GitLabMergeEntry {
        GitLabMergeEntry(
            reference: "hizen/app!\(iid)", title: "Fix login timeout", project: "hizen/app",
            url: "https://git.hizen.example/hizen/app/-/merge_requests/\(iid)", status: status, isYourMove: yourMove,
            end: end, reviewers: ["Asha Rao"], updatedAt: t0)
    }

    private func items(_ store: Store) throws -> [Item] {
        try store.queries.items(of: GitLabMergeRequests.task, since: WorkDay(containing: t0).adding(days: -30))
    }

    private func open(_ store: Store) throws -> [Item] {
        try store.queries.openItems(of: GitLabMergeRequests.task, lifecycle: GitLabMergeRequests.lifecycle)
    }

    @Test func anOpenMergeRequestWaitsOnOthersUntilItIsYourMoveAndClosesWhenMerged() throws {
        let store = try makeStore()
        let first = try store.syncGitLabMergeRequests([entry(1)], folder: "hizen", grant: grant(.gitlab))
        #expect(first.added == 1)
        let item = try #require(try open(store).first)
        #expect(item["text"] == "Fix login timeout !1" && item["reason"] == "Waiting for approval")
        #expect(item.forYou == .waiting && item["person"] == "Asha Rao" && item["project"] == "hizen/app")
        #expect(item["url"] == "https://git.hizen.example/hizen/app/-/merge_requests/1" && item["folder"] == "hizen")

        let same = try store.syncGitLabMergeRequests([entry(1)], folder: "hizen", grant: grant(.gitlab))
        #expect(same.added == 0 && same.changed == 0 && same.closed == 0)

        let ready = try store.syncGitLabMergeRequests(
            [entry(1, "Ready to merge", yourMove: true)], folder: "hizen", grant: grant(.gitlab))
        #expect(ready.changed == 1 && ready.added == 0)
        let updated = try #require(try open(store).first)
        #expect(updated.id == item.id && updated["reason"] == "Ready to merge" && updated.forYou == .asked)

        let merged = try store.syncGitLabMergeRequests(
            [entry(1, "Merged", end: .merged)], folder: "hizen", grant: grant(.gitlab))
        #expect(merged.closed == 1)
        #expect(try open(store).isEmpty)
        let done = try #require(try items(store).first)
        #expect(done["reason"] == "Merged" && done.closed?.outcome == "done")
    }

    @Test func aClosedOrVanishedMergeRequestClosesAndOtherFoldersStay() throws {
        let store = try makeStore()
        try store.syncGitLabMergeRequests([entry(1), entry(2)], folder: "hizen", grant: grant(.gitlab))
        try store.syncGitLabMergeRequests([entry(9)], folder: "other", grant: grant(.gitlab))
        let result = try store.syncGitLabMergeRequests(
            [entry(1, "Closed", end: .closed)], folder: "hizen", grant: grant(.gitlab))
        #expect(result.closed == 2)
        #expect(try open(store).map(\.scope) == ["other:hizen/app!9"])
        let outcomes = Dictionary(uniqueKeysWithValues: try items(store).map { ($0.scope, $0.closed?.outcome) })
        #expect(outcomes["hizen:hizen/app!1"] == "dropped" && outcomes["hizen:hizen/app!2"] == "done")
    }

    @Test func aMergeRequestFinishedBeforeItWasSeenOrClosedInMochiIsNotAdded() throws {
        let store = try makeStore()
        #expect(
            try store.syncGitLabMergeRequests(
                [entry(3, "Merged", end: .merged)], folder: "hizen", grant: grant(.gitlab)
            )
            .added == 0)
        try store.syncGitLabMergeRequests([entry(1)], folder: "hizen", grant: grant(.gitlab))
        try store.close(item: try #require(try open(store).first?.id), as: "done")
        #expect(try store.syncGitLabMergeRequests([entry(1)], folder: "hizen", grant: grant(.gitlab)).added == 0)
        #expect(try open(store).isEmpty)
    }
}
