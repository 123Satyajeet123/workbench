import Foundation
import LocalSources
import Observation
import WorkbenchCore

@Observable
final class MochiModel {
    static let days = 14

    private(set) var proposals: [Proposal] = []
    private(set) var trainingDays = 0
    private(set) var phase = ReadPhase.idle
    let problems = ProblemSlot()
    var problem: String? { problems.text }
    let nowProblems = ProblemSlot()
    var nowProblem: String? { nowProblems.text }
    private(set) var now: NowBrief?
    static let nowKey = StateKey<NowBrief>.json("mochi.now")

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let crew: Crew
    @ObservationIgnored private let makeModel: ModelMaker

    init(store: Store, crew: Crew, makeModel: ((ModelChoice) -> RecordedModel)? = nil) {
        self.store = store
        self.crew = crew
        self.makeModel = ModelMaker(store: store, make: makeModel)
        refresh()
    }

    var waiting: [Proposal] { proposals.filter { $0.decision == .waiting } }
    var canDiscover: Bool { trainingDays >= Mochi.minimumDays && phase != .reading }

    var acceptance: (accepted: Int, decided: Int) {
        let decided = proposals.filter { $0.decision == .accepted || $0.decision == .rejected }
        return (decided.filter { $0.decision == .accepted }.count, decided.count)
    }

    func refresh() {
        problems.attempt("read Mochi's proposals") {
            proposals = try store.queries.proposals()
            trainingDays = Mochi.days(in: try blocks())
            now = try Self.nowKey.load(from: store)
        }
    }

    @discardableResult
    func updateNow(from today: TodayModel) async -> NowBrief? {
        let rows = today.all.rows + today.all.tasks.waiting
        let at = store.clock()
        do {
            let start = today.today.start
            let created = try store.queries.changes(since: start, of: Self.listedTasks(crew)).created
            let closed = try closedToday(since: start, until: at)
            let key = NowBrief.key(day: today.today, rows: rows, created: created, closed: closed)
            if let now, now.key == key { return now }
            let briefer = Briefer(model: try makeModel.current())
            let written =
                try await briefer.brief(
                    open: rows.map { source($0.lead) }, closed: closed.map(source), at: at, key: key)
                ?? NowBrief(at: at, key: key, headline: "Nothing is open.", lines: [], run: nil, dropped: 0)
            try Self.nowKey.save(written, to: store)
            now = written
            nowProblems.dismiss()
            return written
        } catch {
            nowProblems.report("write where things stand", error)
            return nil
        }
    }

    private func closedToday(since start: Date, until end: Date) throws -> [Item] {
        try Self.listedTasks(crew).flatMap {
            try store.queries.closedItems(of: $0, from: start, to: end.addingTimeInterval(1))
        }
        .filter { $0.closed?.outcome != HelperReader.updated && $0.forYou != .fyi }
    }

    private static func listedTasks(_ crew: Crew) -> [String] {
        crew.factKeepers.map(\.machine.task) + [GitLabTodos.task, MyTasks.task]
    }

    private func source(_ item: Item) -> Briefer.Source {
        if let helper = crew.helper(task: item.task) {
            return Briefer.Source(machine: helper.name, fields: helper.spec.fields.map(\.name), item: item)
        }
        return Briefer.Source(machine: TaskLists.sourceName(item), fields: item.fields.keys.sorted(), item: item)
    }

    func evidence(_ proposal: Proposal) -> [Item] {
        let cited = Set(proposal.evidence)
        return ((try? blocks()) ?? []).filter { $0.id.map(cited.contains) == true }
    }

    func discover() async {
        guard canDiscover else { return }
        phase = .reading
        do {
            _ = try await store.grant(for: .screen, at: store.clock())
            let mochi = Mochi(model: try makeModel.current())
            let result = try await mochi.propose(
                blocks: try blocks(), roster: crew.machines.map(\.machine),
                templates: MachineTemplate.all.map {
                    Mochi.Template(id: $0.spec.task, does: $0.detail, views: Array($0.spec.views.keys))
                },
                earlier: proposals)
            try store.saveProposals(result, grant: try await store.grant(for: .screen, at: store.clock()))
            phase = .read(kept: result.proposals.count, dropped: result.dropped)
            problems.dismiss()
        } catch {
            phase = .idle
            problems.report("read your days", error)
        }
        refresh()
    }

    @discardableResult
    func accept(_ proposal: Proposal) -> Int64? {
        guard let template = MachineTemplate.named(proposal.template),
            let id = crew.create(from: template, name: proposal.name), let helper = crew.helper(id: id)
        else {
            problems.show("Mochi's proposal names a template this version does not have.")
            return nil
        }
        crew.edit(helper, brief: proposal.brief)
        crew.show(helper, as: proposal.view)
        decide(proposal, .accepted)
        return id
    }

    func decide(_ proposal: Proposal, _ decision: Proposal.Decision) {
        guard let id = proposal.id else { return }
        problems.attempt("save the decision") { try store.decide(id, decision) }
        refresh()
    }

    private func blocks() throws -> [Item] {
        guard let timeline = crew.timeline else { return [] }
        let since = WorkDay(containing: store.clock()).adding(days: -Self.days)
        return try store.queries.items(of: timeline.spec.task, since: since).filter { EvalSplit($0.day) == .dev }
    }
}
