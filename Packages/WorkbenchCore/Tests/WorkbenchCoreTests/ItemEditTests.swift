import Foundation
import Testing

@testable import WorkbenchCore

@Suite struct ItemEditTests {
    private let today = WorkDay(containing: t0)

    private func seededFact(_ store: Store, text: String, eta: String) throws -> Int64 {
        try store.writer.write { db in
            try Store.insertItem(
                db, task: HelperSpec.team.task, run: nil, day: today, scope: "team", source: .typed,
                cite: (1, 1), span: (t0, t0), fields: ["kind": "commitment", "text": text, "eta": eta], quote: text,
                at: t0)
        }
    }

    private func fact(_ store: Store) throws -> Item {
        try #require(try store.queries.items(of: HelperSpec.team.task, on: today).first)
    }

    @Test func anEditKeepsTheOldWordingAndTheQuoteAndAddsNoMark() throws {
        let store = try makeStore()
        let id = try seededFact(store, text: "Send the deck", eta: "")
        try store.edit(item: id, to: ItemEdit(text: "Send Ravi the seed deck", due: today.adding(days: 1), at: "10:00"))
        let item = try fact(store)
        #expect(item["text"] == "Send Ravi the seed deck" && item["eta"] == today.adding(days: 1).description)
        #expect(item["at"] == "10:00" && item["was.text"] == "Send the deck" && item["was.eta"] == "")
        #expect(item["was.at"] == "" && item.editedFields == ["at", "eta", "text"])
        #expect(item.quote == "Send the deck" && item.state == .proposed)
    }

    @Test func aSecondEditKeepsTheFirstOldValueAndClearsWhatIsRemoved() throws {
        let store = try makeStore()
        let id = try seededFact(store, text: "Send the deck", eta: today.description)
        try store.edit(item: id, to: ItemEdit(text: "Send Ravi the deck", due: today, at: nil))
        try store.edit(item: id, to: ItemEdit(text: "Again", due: nil, at: nil))
        let item = try fact(store)
        #expect(item["text"] == "Again" && item["was.text"] == "Send the deck")
        #expect(item.fields["eta"] == nil && item["was.eta"] == today.description)
        #expect(item.editedFields == ["eta", "text"])
    }

    @Test func anEditThatChangesNothingLeavesTheItemAlone() throws {
        let store = try makeStore()
        let id = try seededFact(store, text: "Send the deck", eta: "")
        try store.edit(item: id, to: ItemEdit(text: "Send the deck", due: nil, at: nil))
        let item = try fact(store)
        #expect(item.editedFields.isEmpty && item.fields["was.text"] == nil)
    }

    @Test func aGitLabSyncKeepsAnEditedTitleAndStillUpdatesTheStatus() throws {
        let store = try makeStore()
        func entry(_ status: String) -> GitLabMergeEntry {
            GitLabMergeEntry(
                reference: "hizen/app!1", title: "Fix login timeout", project: "hizen/app",
                url: "https://git.hizen.example/hizen/app/-/merge_requests/1", status: status, isYourMove: false,
                end: nil, reviewers: ["Asha Rao"], updatedAt: t0)
        }
        try store.syncGitLabMergeRequests([entry("Waiting for approval")], folder: "hizen", grant: grant(.gitlab))
        let open = {
            try store.queries.openItems(of: GitLabMergeRequests.task, lifecycle: GitLabMergeRequests.lifecycle)
        }
        let id = try #require(try open().first?.id)
        try store.edit(item: id, to: ItemEdit(text: "Get login fix merged", due: today, at: nil))
        try store.syncGitLabMergeRequests([entry("Ready to merge")], folder: "hizen", grant: grant(.gitlab))
        let item = try #require(try open().first)
        #expect(item["text"] == "Get login fix merged" && item["reason"] == "Ready to merge")
    }

    @Test func whatAMachineSaidIsTheFieldsBeforeAnyEdit() throws {
        let store = try makeStore()
        let id = try seededFact(store, text: "Send the deck", eta: "")
        try store.edit(item: id, to: ItemEdit(text: "Send Ravi the seed deck", due: today, at: "10:00"))
        let said = try fact(store).asSaid
        #expect(said.fields == ["kind": "commitment", "text": "Send the deck", "eta": "", "at": ""])
    }
}
