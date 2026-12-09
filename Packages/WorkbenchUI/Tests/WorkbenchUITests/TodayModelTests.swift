import CaptureService
import Foundation
import Testing
import WorkbenchCore

@testable import WorkbenchUI

@Suite struct TodayModelTests {
    private let noon: Date = {
        Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_790_000_000))!
    }()

    private struct Setup {
        let store: Store
        let crew: Crew
        let model: TodayModel
        let clock: TestClock

        var pip: HelperModel { crew.machines.first { $0.spec.task == HelperSpec.team.task }! }
        var today: WorkDay { WorkDay(containing: clock.now) }
        func fact(_ id: Int64) throws -> Item {
            try #require(store.queries.items(of: HelperSpec.team.task, on: today).first { $0.id == id })
        }
    }

    private func setup(sample: Bool = true) async throws -> Setup {
        let clock = TestClock(noon)
        let store = try scratchStore(clock: { clock.now })
        try store.seedMachines(MachineTemplate.seeded.map { ($0.spec, $0.name) })
        let crew = Crew(
            store: store, capture: try CaptureService(store: store), founder: { "Kabir" }, notifier: FakeNotifier())
        if sample { try await TodaySample.populate(store: store, crew: crew) }
        return Setup(store: store, crew: crew, model: TodayModel(store: store, crew: crew), clock: clock)
    }

    @Test func theSampleDayListsTheActFindingTodayThenUndatedAsksAndWaitsOnPromisesByDueDay() async throws {
        let day = try await setup()
        let sections = day.model.tasks.sections
        #expect(sections.map(\.bucket) == [.today, .noDate])
        #expect(sections.map { $0.rows.map(\.id) } == [[8], [2, 3]])
        #expect(sections.map { $0.rows.map(\.reason) } == [[.alert], [.asks, .asks]])
        #expect(day.model.tasks.waiting.map(\.id) == [6, 1])
        #expect(day.model.tasks.dueNowCount == 1)
    }

    @Test func sinceYouLastLookedListsTasksReadAfterYourLastLookUntilYouSayGotIt() async throws {
        let day = try await setup(sample: false)
        day.model.look()
        #expect(day.model.sinceLook.isEmpty, "a first look has nothing to compare with")
        day.clock.set(noon.addingTimeInterval(3600))
        try await TodaySample.populate(store: day.store, crew: day.crew)
        day.model.look()
        #expect(day.model.sinceLook.new.map(\.id) == [2, 3, 6, 1] && day.model.sinceLook.moved.isEmpty)
        day.model.refresh()
        #expect(day.model.sinceLook.new.count == 4, "it stays while you are on the page")
        day.model.caughtUp()
        #expect(day.model.sinceLook.isEmpty)
        day.model.look()
        #expect(day.model.sinceLook.isEmpty)
    }

    @Test func anAddedTaskShowsUnderTodayAndDoneClosesIt() async throws {
        let day = try await setup()
        #expect(day.model.addTask("call Ravi 5pm", folder: nil))
        let row = try #require(
            day.model.tasks.sections.first { $0.bucket == .today }?.rows.first { $0.reason == .yours })
        #expect(day.model.title(of: row.open[0]) == "call Ravi" && row.open[0]["at"] == "17:00")
        day.model.markRowDone(row)
        #expect(try day.store.queries.openMyTasks().isEmpty && !day.model.listed.contains(row.id))
        day.model.undo()
        #expect(day.model.listed.contains(row.id))
    }

    private func addMergeRequest(titled title: String, reviewer: String, to day: Setup) async throws {
        try day.store.savePolicy(
            CapturePolicy(switches: [.telegram: true, .gitlab: true], allowList: [.telegram: ["group"]]))
        try day.store.syncGitLabMergeRequests(
            [
                GitLabMergeEntry(
                    reference: "hizen/app!1", title: title, project: "hizen/app",
                    url: "https://git.hizen.example/hizen/app/-/merge_requests/1", status: "Ready to merge",
                    isYourMove: true, end: nil, reviewers: [reviewer], updatedAt: noon)
            ], folder: "", grant: try await day.store.grant(for: .gitlab, at: noon))
        day.model.refresh()
    }

    private func mixedRow(_ day: Setup) async throws -> TaskRow {
        try await addRelay(to: day)
        try await addMergeRequest(titled: "Waiting on the API keys", reviewer: "Neel", to: day)
        let row = try #require(day.model.rows.first { $0.open.count == 2 })
        #expect(row.sources == ["Telegram", "GitLab"])
        return row
    }

    @Test func doneOnARowMixingAFactAndAGitLabItemClosesEachUnderItsOwnLifecycle() async throws {
        let day = try await setup(sample: false)
        let row = try await mixedRow(day)
        day.model.markRowDone(row)
        let outcomes = try row.open.map { item in
            try day.store.queries.items(of: item.task, since: day.today).first { $0.id == item.id }?.closed?.outcome
        }
        #expect(outcomes == ["resolved", "done"])
    }

    @Test func editingOnlyTheWordingOfAMergedRowKeepsEachCopysTime() async throws {
        let day = try await setup(sample: false)
        try await addRelay(to: day)
        let single = try #require(day.model.rows.first)
        day.model.edit(single, to: ItemEdit(text: "", due: nil, at: "10:00"), changing: ["at"])
        try await addMergeRequest(titled: "Waiting on the API keys", reviewer: "Neel", to: day)
        let row = try #require(day.model.rows.first { $0.open.count == 2 })
        day.model.edit(row, to: ItemEdit(text: "Get the API keys from Neel", due: nil, at: nil), changing: ["text"])
        let relay = try #require(day.model.row(containing: single.id)?.open.first { $0.id == single.id })
        #expect(relay["at"] == "10:00" && relay["text"] == "Get the API keys from Neel")
    }

    @Test func anEditedDealActionShowsItsNewWording() async throws {
        let day = try await setup(sample: false)
        let action = Item(
            id: 1, task: DealAction.task, day: day.today, scope: "", source: .typed, citeFirst: 0, citeLast: 0,
            start: noon, end: noon, fields: ["text": "Get the cap table today"], quote: "Get the cap table", run: nil)
        #expect(day.model.title(of: action) == "Get the cap table today")
    }

    @Test func alertsAndWatchRowsCannotBeEdited() {
        #expect(!TaskRow.Reason.alert.isEditable && !TaskRow.Reason.watch.isEditable)
        #expect(TaskRow.Reason.asks.isEditable && TaskRow.Reason.yours.isEditable)
    }

    @Test func deletingYourTaskCanBeUndone() async throws {
        let day = try await setup(sample: false)
        #expect(day.model.addTask("call Ravi", folder: nil))
        let mine = try #require(try day.store.queries.openMyTasks().first)
        day.model.delete(mine)
        #expect(try day.store.queries.openMyTasks().isEmpty && day.model.undoable != nil)
        day.model.undo()
        #expect(try day.store.queries.openMyTasks().map(\.id) == [mine.id])
    }

    @Test func notSameSplitsARowAndStaysSplitAfterRelaunch() async throws {
        let day = try await setup(sample: false)
        let row = try await mixedRow(day)
        day.model.notSame(row.open[1], in: row)
        #expect(day.model.rows.allSatisfy { $0.open.count == 1 } && day.model.rows.count == 2)
        let again = TodayModel(store: day.store, crew: day.crew)
        #expect(again.rows.allSatisfy { $0.open.count == 1 } && again.rows.count == 2)
    }

    @Test func teamAndProjectsHaveOneLinePerScopeAndProjectsCountTheirOpenFacts() async throws {
        let day = try await setup()
        #expect(day.model.team.map(\.subject) == ["Asha", "Meera", "Raj"])
        #expect(day.model.projects.map(\.subject) == ["Hiring", "Login", "Payments"])
        #expect(day.model.projects.map(\.openCount) == [2, 2, 1])
        #expect(day.model.team[0].facts.compactMap(\.id) == [1, 2, 7])
    }

    @discardableResult
    private func addRelay(to day: Setup) async throws -> Machine {
        let relay = try day.store.createMachine(from: .teamTelegram, name: "Relay")
        let reply =
            #"{"items":[{"kind":"blocker","text":"Waiting on the API keys","person":"Neel","project":"Payments","eta":"","at":"","asks":"you","stance":"said","cite":1,"quote":"need the API keys"}],"closes":[]}"#
        let evidence = EvidenceSet(
            lines: [Evidence(id: 1, start: noon, line: "Neel: need the API keys", quotable: ["need the API keys"])],
            context: ["members": ["Neel"]])
        let result = try await HelperReader(
            spec: relay.spec, model: RecordedModel(ScriptedModel(reply), store: day.store)
        ).read(day: day.today, scope: "group", evidence: evidence)
        try day.store.savePolicy(CapturePolicy(switches: [.telegram: true], allowList: [.telegram: ["group"]]))
        try day.store.saveReading(
            result, of: relay.spec, day: day.today, scope: "group",
            grant: try await day.store.grant(for: .telegram, label: "group", at: noon))
        day.crew.reload()
        day.model.refresh()
        return relay
    }

    @Test func relaysTelegramFactsSitBesidePipsAndDoneClosesThem() async throws {
        let day = try await setup()
        let relay = try await addRelay(to: day)

        let neel = try #require(day.model.people.first { $0.name == "Neel" })
        #expect(day.model.people.contains { $0.name == "Asha" })
        #expect(day.model.listed.contains(try #require(neel.open.first?.id)))
        day.model.perform(.done, on: neel.open, text: "Done")
        #expect(try day.store.queries.items(of: relay.task, on: day.today).first?.closed?.outcome == "resolved")
    }

    @Test func eachFolderShowsOnlyItsOwnMachinesWhileAllKeepsEverything() async throws {
        let day = try await setup()
        let relay = try await addRelay(to: day)
        #expect(day.model.scopes.isEmpty, "without folders there is one list")
        let hizen = try #require(day.crew.createFolder(named: "Hizen"))
        let navabrava = try #require(day.crew.createFolder(named: "Navabrava"))
        day.crew.move(day.pip, to: hizen)
        day.crew.move(try #require(day.crew.helper(id: relay.id)), to: navabrava)
        day.model.refresh()

        #expect(day.model.scopes.map(\.name) == ["Hizen", "Navabrava"])
        let first = try #require(day.model.scope(hizen.id))
        let second = try #require(day.model.scope(navabrava.id))
        #expect(first.people.map(\.name) == ["Asha", "Meera", "Raj"] && second.people.map(\.name) == ["Neel"])
        #expect(
            second.projectGroups.map(\.name) == ["Payments"] && first.projectGroups.contains { $0.name == "Payments" })
        #expect(first.team.map(\.subject) == ["Asha", "Meera", "Raj"] && second.team.isEmpty)
        #expect(second.rows.map(\.reason) == [.asks])
        #expect(first.rows.contains { $0.reason == .alert }, "the checker's findings follow Pip into its folder")
        #expect(Set(day.model.people.map(\.name)) == ["Asha", "Meera", "Neel", "Raj"])
        #expect(first.listed.union(second.listed) == day.model.listed)
    }

    @Test func allSplitsTasksByFolderAndLeavesOutFoldersWithNoTasks() async throws {
        let day = try await setup()
        let relay = try await addRelay(to: day)
        #expect(day.model.taskFolders.map(\.name) == ["All"], "without folders there is one list")
        let hizen = try #require(day.crew.createFolder(named: "Hizen"))
        let navabrava = try #require(day.crew.createFolder(named: "Navabrava"))
        _ = try #require(day.crew.createFolder(named: "Empty"))
        day.crew.move(day.pip, to: hizen)
        day.crew.move(try #require(day.crew.helper(id: relay.id)), to: navabrava)
        day.model.refresh()
        #expect(day.model.taskFolders.map(\.name) == ["Hizen", "Navabrava"])
        #expect(Set(day.model.taskFolders.flatMap(\.rows).map(\.id)) == Set(day.model.rows.map(\.id)))
    }

    @Test func machinesOutsideAnyFolderAreListedLast() async throws {
        let day = try await setup()
        let relay = try await addRelay(to: day)
        let navabrava = try #require(day.crew.createFolder(named: "Navabrava"))
        day.crew.move(try #require(day.crew.helper(id: relay.id)), to: navabrava)
        day.model.refresh()
        #expect(day.model.scopes.map(\.name) == ["Navabrava", "Not in a folder"])
        #expect(day.model.scope(FolderKey.unsorted)?.people.map(\.name) == ["Asha", "Meera", "Raj"])
        day.crew.setPaused(navabrava, true)
        day.model.refresh()
        #expect(
            day.model.scope(navabrava.id)?.isPaused == true && day.model.scope(FolderKey.unsorted)?.isPaused == false)
    }

    @Test func aDayWithNothingShowsNothingAndSaysSo() async throws {
        let day = try await setup(sample: false)
        #expect(day.model.isEmpty && day.model.team.isEmpty && day.model.projects.isEmpty)
        #expect(day.model.people.isEmpty && day.model.projectGroups.isEmpty)
    }

    @Test func todayFollowsAReadingThroughTheCrewsSignalThatItemsChanged() async throws {
        let day = try await setup(sample: false)
        try await TodaySample.populate(store: day.store, crew: day.crew)
        #expect(day.model.isEmpty, "nothing tells Today yet")
        day.pip.itemsChanged()
        #expect(!day.model.isEmpty && day.model.listed.count == 5)
    }

    @Test func doneClosesABlockerAsResolvedAndItLeavesNeedsYouButStaysInItsGroup() async throws {
        let day = try await setup()
        day.model.perform(.done, on: [try day.fact(2)], text: "Done")
        #expect(try day.fact(2).closed?.outcome == "resolved")
        #expect(!day.model.listed.contains(2))
        let asha = try #require(day.model.people.first { $0.name == "Asha" })
        #expect(!asha.open.contains { $0.id == 2 } && asha.rest.contains { $0.id == 2 })
    }

    @Test func aClosedFactShowsAsDoneAndItsTickReopensIt() async throws {
        let day = try await setup()
        let blocker = try day.fact(2)
        #expect(day.model.isClosable(blocker) && !day.model.isDone([blocker]))
        day.model.perform(.done, on: [blocker], text: "Done")
        #expect(day.model.isDone([try day.fact(2)]))
        day.model.reopen([try day.fact(2)])
        #expect(try day.fact(2).closed == nil && !day.model.isDone([try day.fact(2)]))
        #expect(day.model.listed.contains(2) && day.model.undoable == nil)
    }

    @Test func anUpdateThatAsksNothingHasNoTickButAFindingDoes() async throws {
        let day = try await setup()
        let finished = try day.fact(4)
        #expect(finished["kind"] == "done" && !day.model.isClosable(finished) && !day.model.isDone([finished]))
        #expect(day.model.isClosable(try #require(day.model.row(containing: 8)?.open.first)))
    }

    @Test func rightConfirmsAFactAndLeavesItWhereItIs() async throws {
        let day = try await setup()
        day.model.perform(.right, on: [try day.fact(2)], text: "Marked right")
        let marked = try day.fact(2)
        #expect(marked.state == .confirmed && marked.closed == nil)
        #expect(day.model.listed.contains(2))
    }

    @Test func mochiAsksTheRandomQuestionAndAnAnswerMarksIt() async throws {
        let day = try await setup()
        let review = ReviewModel(store: day.store, crew: day.crew)
        let question = try #require(review.question)
        #expect(question.askedWith != nil)
        review.answer(question, .rejected)
        let saved = try day.store.queries.items(of: question.task, on: question.day).first { $0.id == question.id }
        #expect(saved?.state == .rejected)
        #expect(review.question?.id != question.id)
    }

    @Test func oneMessageGivenToThreePeopleIsOneRowAndDoneClosesItForAll() async throws {
        let day = try await setup(sample: false)
        func copy(_ person: String, text: String = "Update the status of outstanding issues") -> Item {
            Item(
                task: day.pip.spec.task, day: day.today, scope: "", source: .whatsapp, citeFirst: 7, citeLast: 7,
                start: noon, end: noon,
                fields: ["person": person, "project": "Release", "kind": "plan", "text": text, "asks": "you"],
                quote: "Kindly update all status", run: RunID(1))
        }
        let copies = [copy("Jonathan"), copy("Nishith"), copy("Althaf"), copy("Asha", text: "Ship the build")]
        let groups = TodayModel.bundles(copies, key: TodayModel.copyKey)
        #expect(groups.map { $0.map { $0["person"] } } == [["Jonathan", "Nishith", "Althaf"], ["Asha"]])
    }

    @Test func undoReopensWhatDoneClosed() async throws {
        let day = try await setup()
        day.model.perform(.done, on: [try day.fact(3)], text: "Done")
        #expect(!day.model.listed.contains(3) && day.model.undoable != nil)
        day.model.undo()
        #expect(day.model.listed.contains(3) && day.model.undoable == nil)
        #expect(try day.fact(3).closed == nil)
    }

    @Test func doneOnAFindingClosesItAsHandled() async throws {
        let day = try await setup()
        let finding = try #require(day.model.row(containing: 8)?.open.first)
        day.model.perform(.done, on: [finding], text: "Done")
        #expect(!day.model.listed.contains(8))
        #expect(
            try day.store.queries.items(of: finding.task, on: day.today).first?.closed?.outcome == "handled")
    }

    @Test func notRelevantOnASummaryLineHidesItsFactsAndTheLineLeaves() async throws {
        let day = try await setup()
        let line = try #require(day.model.team.first { $0.subject == "Meera" })
        day.model.perform(.notRelevant, on: line.facts, text: "Hidden")
        #expect(!day.model.team.contains { $0.subject == "Meera" })
        #expect(!day.model.people.contains { $0.name == "Meera" })
        #expect(!day.model.projects.contains { $0.subject == "Hiring" })
        #expect(!day.model.listed.contains(6))
    }

    @Test func aHiddenFactStaysOnItsMachinesPageShownAsHidden() async throws {
        let day = try await setup()
        day.model.perform(.notRelevant, on: [try day.fact(5)], text: "Hidden")
        let shown = try #require(day.pip.open.first { $0.id == 5 })
        #expect(shown.hiding == .hidden && shown.state == .confirmed)
    }

    @Test func wrongHidesTheFactAndMarksItRejected() async throws {
        let day = try await setup()
        day.model.perform(.wrong, on: [try day.fact(3)], text: "Hidden")
        #expect(try day.fact(3).state == .rejected)
        #expect(!day.model.listed.contains(3))
        #expect(!(day.model.people.first { $0.name == "Raj" }?.open.contains { $0.id == 3 } ?? false))
    }

    @Test func aSnoozedFactIsGoneUntilItsDayThenReturns() async throws {
        let day = try await setup()
        let until = day.today.adding(days: 2)
        day.model.perform(.snooze(until: until), on: [try day.fact(2)], text: "Snoozed")
        #expect(!day.model.listed.contains(2))
        day.clock.set(until.start.addingTimeInterval(-60))
        day.model.refresh()
        #expect(!day.model.listed.contains(2))
        day.clock.set(until.start)
        day.model.refresh()
        #expect(day.model.listed.contains(2))
    }

    @Test func undoingAnActionOnASummaryLineBringsTheLineBack() async throws {
        let day = try await setup()
        let line = try #require(day.model.team.first { $0.subject == "Raj" })
        day.model.perform(.wrong, on: line.facts, text: "Hidden")
        #expect(!day.model.team.contains { $0.subject == "Raj" })
        day.model.undo()
        #expect(day.model.team.contains { $0.subject == "Raj" })
    }

    @Test func aFactOlderThanAWeekStaysWhileOpenAndLeavesTheWindowWhenDone() async throws {
        let day = try await setup()
        let weekLater = day.today.adding(days: 9)
        day.clock.set(weekLater.start.addingTimeInterval(3600))
        day.model.refresh()
        #expect(day.model.people.first { $0.name == "Asha" }?.open.map(\.id) == [1, 2])
        #expect(day.model.people.first { $0.name == "Raj" }?.rest.isEmpty == true)
    }

    @Test func aLineAroundACitedMessageIncludesItsNeighboursAndNothingFarther() {
        let item = Item(
            task: "t", day: WorkDay(containing: noon), scope: "", source: .whatsapp, citeFirst: 11, citeLast: 11,
            start: noon, end: noon, fields: [:], quote: "q", run: RunID(1))
        let lines = (8...15).map { Evidence(id: Int64($0), start: noon, line: "line \($0)", quotable: []) }
        let window = ChatLine.around(item, in: lines, reach: 2)
        #expect(window.map(\.id) == [9, 10, 11, 12, 13])
        #expect(window.filter(\.isCited).map(\.id) == [11])
    }
}
