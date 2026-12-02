import Foundation
import Testing

@testable import WorkbenchCore

func taskFact(
    _ id: Int64, text: String, person: String = "", project: String = "", eta: String = "",
    source: SourceKind = .whatsapp, task: String = HelperSpec.team.task, asks: String = "promised",
    day: WorkDay = WorkDay(containing: t0)
) -> Item {
    var item = Item(
        id: id, task: task, day: day, scope: "", source: source, citeFirst: 1, citeLast: 1, start: t0, end: t0,
        fields: ["kind": "commitment", "text": text, "person": person, "project": project, "eta": eta, "asks": asks],
        quote: text, run: nil)
    item.start = day.start.addingTimeInterval(Double(id))
    return item
}

@Suite struct TaskMergeTests {
    private func ids(_ groups: [[Item]]) -> [[Int64]] { groups.map { $0.compactMap(\.id) } }

    @Test func theSamePromiseFromChatAndMailMerges() {
        let chat = taskFact(1, text: "Send Ravi the seed deck", person: "Ravi", eta: "2026-09-22")
        let mail = taskFact(
            2, text: "send the seed deck to Ravi", person: "ravi", eta: "2026-09-23", source: .mail, task: "team.mail")
        #expect(ids(TaskMerge.groups([chat, mail], folder: { _ in "" }, notSame: [])) == [[1, 2]])
    }

    @Test func differentFoldersDueDaysApartOrSplitPairsStayApart() {
        let a = taskFact(1, text: "Send Ravi the seed deck", person: "Ravi", eta: "2026-09-22")
        let farther = taskFact(2, text: "Send Ravi the seed deck", person: "Ravi", eta: "2026-09-25", task: "b")
        let otherFolder = taskFact(3, text: "Send Ravi the seed deck", person: "Ravi", eta: "2026-09-22", task: "c")
        let split = taskFact(4, text: "Send Ravi the seed deck", person: "Ravi", eta: "2026-09-22", task: "d")
        let groups = TaskMerge.groups(
            [a, farther, otherFolder, split], folder: { $0.id == 3 ? "f2" : "f1" }, notSame: [ItemPair(4, 1)])
        #expect(ids(groups) == [[1], [2], [3], [4]])
    }

    @Test func oneDatedAndOneUndatedDoNotMerge() {
        let dated = taskFact(1, text: "Send Ravi the seed deck", person: "Ravi", eta: "2026-09-22")
        let undated = taskFact(2, text: "Send Ravi the seed deck", person: "Ravi", task: "b")
        #expect(!TaskMerge.isSame(dated, undated, folder: { _ in "" }, notSame: []))
    }

    @Test func aReviewerListMatchesWholeNamesOnly() {
        let mr = taskFact(1, text: "Fix login timeout", person: "Asha, Neel", project: "web")
        let neel = taskFact(2, text: "Fix login timeout copy", person: "neel", project: "docs", task: "b")
        let nee = taskFact(3, text: "Fix login timeout copy", person: "Nee", project: "docs", task: "b")
        let unrelated = taskFact(4, text: "Review billing page", person: "Neel", project: "web", task: "b")
        #expect(TaskMerge.isSame(mr, neel, folder: { _ in "" }, notSame: []))
        #expect(!TaskMerge.isSame(mr, nee, folder: { _ in "" }, notSame: []))
        #expect(!TaskMerge.isSame(mr, unrelated, folder: { _ in "" }, notSame: []))
    }

    @Test func noSharedPersonOrProjectMeansNoMerge() {
        let a = taskFact(1, text: "Send the seed deck", person: "Ravi")
        let b = taskFact(2, text: "Send the seed deck", person: "Meera", task: "b")
        #expect(!TaskMerge.isSame(a, b, folder: { _ in "" }, notSame: []))
    }

    @Test func oneSharedWordIsNotEnough() {
        #expect(!TaskMerge.isSimilar("Send deck", "Review deck"))
        #expect(TaskMerge.isSimilar("Send the seed deck", "seed deck send please"))
    }

    @Test func twoItemsFromTheSameFeedNeverMerge() {
        let first = taskFact(1, text: "Fix login timeout !1", person: "Asha", source: .gitlab, task: "gitlab.todos")
        let second = taskFact(2, text: "Fix login timeout !2", person: "Asha", source: .gitlab, task: "gitlab.todos")
        #expect(!TaskMerge.isSame(first, second, folder: { _ in "" }, notSame: []))
    }

    @Test func twoItemsFromTheSameFeedStayApartEvenThroughAThirdItem() {
        let first = taskFact(1, text: "Fix login timeout", person: "Asha", source: .gitlab, task: "gitlab.todos")
        let chat = taskFact(2, text: "Fix login timeout", person: "Asha")
        let second = taskFact(3, text: "Fix login timeout", person: "Asha", source: .gitlab, task: "gitlab.todos")
        #expect(ids(TaskMerge.groups([first, chat, second], folder: { _ in "" }, notSame: [])) == [[1, 2], [3]])
    }

    @Test func aClosedItemJoinsOneRowButNeverBridgesTwo() {
        let a = taskFact(1, text: "send seed deck", person: "Ravi", eta: "2026-09-22")
        var b = taskFact(
            2, text: "send seed deck tonight", person: "Ravi", project: "Acme", eta: "2026-09-23", task: "b")
        b.closed = Item.Closed(outcome: "done", quote: nil, at: t0)
        let c = taskFact(3, text: "seed deck tonight final version", project: "acme", eta: "2026-09-24", task: "c")
        #expect(ids(TaskMerge.groups([a, b, c], folder: { _ in "" }, notSame: [])) == [[1, 2], [3]])
    }

    @Test func mergingIsTransitive() {
        let a = taskFact(1, text: "send seed deck", person: "Ravi", eta: "2026-09-22")
        let b = taskFact(
            2, text: "send seed deck tonight", person: "Ravi", project: "Acme", eta: "2026-09-23", task: "b")
        let c = taskFact(3, text: "seed deck tonight final version", project: "acme", eta: "2026-09-24", task: "c")
        #expect(!TaskMerge.isSame(a, c, folder: { _ in "" }, notSame: []))
        #expect(ids(TaskMerge.groups([a, b, c], folder: { _ in "" }, notSame: [])) == [[1, 2, 3]])
    }
}
