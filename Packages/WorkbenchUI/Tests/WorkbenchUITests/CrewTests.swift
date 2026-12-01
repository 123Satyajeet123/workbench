import CaptureService
import Foundation
import LocalSources
import Testing
import WorkbenchCore

@testable import WorkbenchUI

@Suite struct CrewTests {
    private func crew() throws -> (Crew, Store) {
        let store = try scratchStore()
        try store.seedMachines(MachineTemplate.seeded.map { ($0.spec, $0.name) })
        let capture = try CaptureService(store: store)
        return (Crew(store: store, capture: capture, founder: { "Kabir" }, notifier: FakeNotifier()), store)
    }

    @Test func theCrewComesFromTheStoreAndMochiHoldsTheTimeline() throws {
        let (crew, _) = try crew()
        #expect(crew.machines.map(\.name) == ["Pip", "Timeline"])
        #expect(crew.timeline?.spec.task == HelperSpec.timeline.task)
        #expect(crew.crew.map(\.name) == ["Pip"])
    }

    @Test func machinesMoveIntoFoldersThatPauseTogetherAndKeepAMachinesOwnPause() throws {
        let (crew, store) = try crew()
        let pip = try #require(crew.team)
        let relayID = try #require(crew.create(from: .teamTelegram, name: "Relay"))
        let quietID = try #require(crew.create(from: .team, name: "Quiet"))
        let relay = try #require(crew.helper(id: relayID))
        let quiet = try #require(crew.helper(id: quietID))
        let hizen = try #require(crew.createFolder(named: "  Hizen "))
        #expect(crew.createFolder(named: "  ") == nil)
        crew.move(pip, to: hizen)
        crew.move(relay, to: hizen)
        crew.move(quiet, to: hizen)
        crew.setPaused(quiet, true)
        #expect(crew.folders.map(\.name) == ["Hizen"])
        #expect(crew.machines(in: hizen).map(\.name) == ["Pip", "Relay", "Quiet"] && crew.machines(in: nil).isEmpty)

        crew.setPaused(hizen, true)
        #expect(pip.isPaused && relay.isPaused && pip.isPausedByFolder && pip.machine.state == .active)
        crew.togglePause(relay)
        #expect(!pip.isPaused && !relay.isPaused, "resuming a machine paused by its folder resumes the folder")
        #expect(quiet.isPaused, "a machine paused on its own stays paused")

        let reopened = Crew(store: store, capture: try CaptureService(store: store), founder: { "Kabir" })
        #expect(reopened.folders.map(\.name) == ["Hizen"] && reopened.folder(of: reopened.team!)?.id == hizen.id)

        crew.rename(hizen, to: "Hizen Labs")
        crew.move(relay, to: nil)
        #expect(crew.folder(of: pip)?.name == "Hizen Labs" && crew.folder(of: relay) == nil)
        let renamed = try #require(crew.folders.first)
        crew.delete(renamed)
        #expect(crew.folders.isEmpty && crew.folder(of: pip) == nil && crew.machines(in: nil).count == 3)
        #expect(try MachineKey.folder(pip.spec.task).load(from: store)?.isEmpty != false)
        #expect(crew.problem == nil)
    }

    @Test func aMachineIsAddedStraightIntoAFolder() throws {
        let (crew, _) = try crew()
        let hizen = try #require(crew.createFolder(named: "Hizen"))
        let id = try #require(crew.create(from: .teamTelegram, name: "Relay", in: hizen))
        let relay = try #require(crew.helper(id: id))
        #expect(crew.folder(of: relay)?.id == hizen.id && crew.machines(in: hizen).map(\.name) == ["Relay"])
    }

    @Test func deletingAMachinesDataForgetsItsFolder() throws {
        let (crew, store) = try crew()
        let pip = try #require(crew.team)
        let hizen = try #require(crew.createFolder(named: "Hizen"))
        crew.move(pip, to: hizen)
        try store.delete(.machine(pip.spec.task))
        #expect(try MachineKey.folder(pip.spec.task).load(from: store) == nil)
    }

    @Test func aMachineIsAddedRenamedGivenANewBriefPausedAndDeleted() throws {
        let (crew, store) = try crew()
        let id = try #require(crew.create(from: .team, name: "Deal intake"))
        let deals = try #require(crew.helper(id: id))
        #expect(crew.crew.map(\.name) == ["Pip", "Deal intake"])
        crew.rename(deals, to: "Inbound deals")
        #expect(crew.helper(id: id) === deals && deals.name == "Inbound deals")
        crew.edit(deals, brief: "List each new startup that wrote to us, with its sector.")
        #expect(deals.spec.brief == "List each new startup that wrote to us, with its sector.")
        crew.setPaused(deals, true)
        #expect(deals.isPaused)
        crew.setPaused(deals, false)
        #expect(!deals.isPaused)
        crew.delete(deals)
        #expect(crew.helper(id: id) == nil && crew.crew.map(\.name) == ["Pip"])
        #expect(try store.queries.machines().map(\.name) == ["Pip", "Timeline"])
        #expect(crew.problem == nil)
    }

    @Test func aPausedMachineReadsNothing() async throws {
        let store = try scratchStore()
        try store.savePolicy(CapturePolicy(switches: [.screen: true]))
        let model = ScriptedModel(#"{"items":[]}"#)
        let capture = try CaptureService(store: store)
        let crew = Crew(
            store: store, capture: capture, founder: { "" }, makeModel: { _ in RecordedModel(model, store: store) },
            notifier: FakeNotifier())
        let id = try #require(crew.create(from: .timeline, name: "Second timeline"))
        let helper = try #require(crew.helper(id: id))
        crew.setPaused(helper, true)
        await helper.read()
        #expect(model.inputs.withLock { $0.isEmpty })
        #expect(helper.phase == .idle)
    }

    @Test func aPageSurvivesARestartByItsRawValue() {
        for page in [SidebarSelection.mochi, .timeline, .calls, .crew, .usage, .settings, .machine(42)] {
            #expect(SidebarSelection(rawValue: page.rawValue) == page)
        }
        #expect(SidebarSelection(rawValue: "team") == nil && SidebarSelection(rawValue: "machine:x") == nil)
    }
}

@Suite struct TeamSetupTests {
    @Test func setupAsksForATeamAddsTheFounderAndSavesThePeople() throws {
        let store = try scratchStore()
        let identity = IdentityModel(store: store)
        let model = OnboardingModel(store: store, identity: identity)
        identity.identity.name = "Kabir"
        model.next()
        model.next()
        #expect(model.screen == .team)
        #expect(model.teamModel.team.people.map(\.name) == ["Kabir"])
        model.next()
        #expect(model.screen == .team, "a team needs a name")
        model.teamModel.team.name = "Brave"
        model.teamModel.addPerson()
        model.teamModel.team.people[1].name = "Aditya"
        model.teamModel.team.people[1].role = "Analyst"
        model.next()
        #expect(model.screen == .connect)
        let saved = try #require(try store.queries.team())
        #expect(saved.name == "Brave" && saved.people.map(\.name) == ["Kabir", "Aditya"])
        model.teamModel.remove(at: 0)
        #expect(model.teamModel.team.people.count == 2, "the founder cannot be removed")
    }
}

@Suite struct MachineUpdateOfferTests {
    @Test func theLivePipOfAnEarlierVersionIsOfferedTheUpdateOnceAndKeepsItsTask() throws {
        let store = try scratchStore()
        var old = HelperSpec.team
        old.fields = old.fields.filter { ["person", "kind", "text", "eta"].contains($0.name) }
        old.lifecycle = nil
        try store.seedMachines([(old, "Pip"), (HelperSpec.timeline, "Timeline")])
        let crew = Crew(
            store: store, capture: try CaptureService(store: store), founder: { "Kabir" }, notifier: FakeNotifier())
        let pip = try #require(crew.machines.first { $0.name == "Pip" })
        let timeline = try #require(crew.machines.first { $0.name == "Timeline" })
        #expect(crew.update(for: timeline) == nil, "a current design is not offered anything")
        let offer = try #require(crew.update(for: pip))
        #expect(offer.changes.contains("lets facts open and close"))

        crew.upgrade(pip)
        let updated = try #require(crew.machines.first { $0.name == "Pip" })
        #expect(updated.spec.task == HelperSpec.team.task && updated.spec.lifecycle != nil)
        #expect(crew.update(for: updated) == nil)
    }
}

@Suite struct TeamPickerRowsTests {
    private func members(_ count: Int) throws -> [WhatsAppMember] {
        let json =
            "["
            + (0..<count).map { #"{"jid":"\#($0)@s.whatsapp.net","name":"Person \#($0)"}"# }
            .joined(separator: ",") + "]"
        return try JSONDecoder().decode([WhatsAppMember].self, from: Data(json.utf8))
    }

    @Test func thousandsOfPeopleShowTheTeamThenAFewMatchesOnly() throws {
        let everyone = try members(9510)
        let team: Set<String> = ["9000@s.whatsapp.net"]
        let rows = TeamPicker.rows(everyone, query: "", isTeammate: { team.contains($0.jid) })
        #expect(rows.shown.count == TeamPicker.limit && rows.hidden == 9510 - TeamPicker.limit)
        #expect(rows.shown.first?.name == "Person 9000", "the ticked come first")
        let found = TeamPicker.rows(everyone, query: "Person 951", isTeammate: { team.contains($0.jid) })
        #expect(found.shown.map(\.name).contains("Person 951") && found.shown.count <= TeamPicker.limit)
        let few = TeamPicker.rows(try members(5), query: "", isTeammate: { _ in false })
        #expect(few.shown.count == 5 && few.hidden == 0)
    }
}
