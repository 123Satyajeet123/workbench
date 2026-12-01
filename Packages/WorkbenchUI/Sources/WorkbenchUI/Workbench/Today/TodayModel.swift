import Foundation
import LocalSources
import Observation
import WorkbenchCore

enum FactChoice: Equatable {
    case done, right, notRelevant, wrong
    case snooze(until: WorkDay)
}

struct ChatLine: Identifiable, Equatable {
    var id: Int64
    var time: Date
    var text: String
    var isCited: Bool

    static func around(_ item: Item, in lines: [Evidence], reach: Int64) -> [ChatLine] {
        let cited = item.citeFirst...item.citeLast
        return lines.filter { ($0.id - reach...$0.id + reach).overlaps(cited) }.map {
            ChatLine(id: $0.id, time: $0.start, text: $0.line, isCited: cited.contains($0.id))
        }
    }
}

struct TodayScope: Identifiable {
    var id: String
    var name: String
    var isPaused = false
    var needs: [Need] = []
    var team: [SummaryRow] = []
    var unsummarized: [FactGroup] = []
    var projects: [SummaryRow] = []
    var people: [FactGroup] = []
    var projectGroups: [FactGroup] = []

    var needGroups: [[Need]] { TodayModel.bundles(needs, key: { TodayModel.copyKey($0.item) }) }

    var isEmpty: Bool { needs.isEmpty && team.isEmpty && unsummarized.isEmpty && projects.isEmpty }
}

struct SummaryRow: Identifiable {
    var summary: Summary
    var line: Summary.Line
    var facts: [Item]
    var openCount: Int

    var id: String { summary.scope }
    var subject: String { summary.subject }
}

@Observable
final class TodayModel {
    static let days = 7

    struct Undo: Equatable {
        var plan: [ItemAction: [Int64]]
        var text: String
    }

    private(set) var today: WorkDay
    private(set) var all = TodayScope(id: "", name: "All")
    private(set) var scopes: [TodayScope] = []
    private(set) var isSummarizing = false
    private(set) var meetingCards: [MeetingCard] = []
    private(set) var callFollowUps: [Item] = []
    private(set) var undoable: Undo?
    let problems = ProblemSlot()
    var problem: String? { problems.text }
    private(set) var revision = 0

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let crew: Crew
    @ObservationIgnored private let deals: () -> [WorkObject]
    @ObservationIgnored let meetings: MeetingsModel
    @ObservationIgnored private var daysAsked: Set<WorkDay> = []

    init(
        store: Store, crew: Crew, calendar: (any CalendarEvents)? = nil, deals: @escaping () -> [WorkObject] = { [] },
        defaults: UserDefaults = .standard
    ) {
        self.store = store
        self.crew = crew
        self.deals = deals
        meetings = MeetingsModel(store: store, calendar: calendar, defaults: defaults)
        today = WorkDay(containing: store.clock())
        refresh()
        crew.onItemsChanged { [weak self] in self?.refresh() }
    }

    var needs: [Need] { all.needs }
    var team: [SummaryRow] { all.team }
    var unsummarized: [FactGroup] { all.unsummarized }
    var projects: [SummaryRow] { all.projects }
    var people: [FactGroup] { all.people }
    var projectGroups: [FactGroup] { all.projectGroups }
    var needGroups: [[Need]] { all.needGroups }

    func scope(_ id: String) -> TodayScope? { id.isEmpty ? all : scopes.first { $0.id == id } }

    static func bundles<Element>(_ elements: [Element], key: (Element) -> String) -> [[Element]] {
        var order: [String] = []
        var groups: [String: [Element]] = [:]
        for element in elements {
            let name = key(element)
            if groups[name] == nil { order.append(name) }
            groups[name, default: []].append(element)
        }
        return order.compactMap { groups[$0] }
    }

    static func copyKey(_ item: Item) -> String {
        [item.task, String(item.citeFirst), String(item.citeLast), item.quote, item["kind"], item["text"]]
            .joined(separator: "\u{1F}")
    }

    var isEmpty: Bool {
        all.isEmpty && meetingCards.isEmpty && callFollowUps.isEmpty
    }

    private var factMachines: [Machine] { crew.factKeepers.map(\.machine) }

    func refresh() {
        problems.attempt("read your day", clearing: true) { try load() }
        revision += 1
    }

    func refreshMeetings() async {
        await meetings.refresh()
        buildMeetingCards()
        revision += 1
    }

    private func buildMeetingCards() {
        meetingCards = MeetingPrep.cards(
            for: meetings.meetings, groups: people, rows: team, deals: deals(),
            actions: (try? store.queries.openDealActions()) ?? [], now: store.clock())
    }

    private func load() throws {
        let now = store.clock()
        today = WorkDay(containing: now)
        let dealActions = try store.queries.openDealActions()
        callFollowUps = try recentCallFollowUps(now: now)
        let assigned = dealActions + callFollowUps.filter { $0.closed == nil }
        let gitlab = try
            (store.queries.openItems(of: GitLabTodos.task, lifecycle: GitLabTodos.lifecycle)
            + store.queries.openItems(of: GitLabMergeRequests.task, lifecycle: GitLabMergeRequests.lifecycle))
            .filter { $0.isListed(at: now) }
        let spec = factMachines.first?.spec
        let since = today.adding(days: 1 - Self.days)
        var facts: [String: [Item]] = [:]
        if let lifecycle = spec?.lifecycleOrNone {
            for machine in factMachines {
                facts[machine.task] = try recentFacts(of: machine, lifecycle: lifecycle, since: since)
            }
        }
        let sentinel = crew.sentinel
        let findings = try sentinel.map { try store.queries.items(of: $0.spec.task, on: today) } ?? []
        let lens = Lens(spec: spec, facts: facts, now: now)
        all = try scope(
            id: "", name: "All", keepers: crew.factKeepers, findings: findings, assigned: assigned + gitlab, lens)
        scopes = try folderScopes(sentinel: sentinel, findings: findings, assigned: assigned, gitlab: gitlab, lens)
        buildMeetingCards()
    }

    private struct Lens {
        var spec: HelperSpec?
        var facts: [String: [Item]]
        var now: Date
    }

    private func folderScopes(
        sentinel: HelperModel?, findings: [Item], assigned: [Item], gitlab: [Item], _ lens: Lens
    ) throws
        -> [TodayScope]
    {
        guard !crew.folders.isEmpty else { return [] }
        let places =
            crew.folders.map { (id: $0.id, name: $0.name, folder: Optional($0)) }
            + [(id: FolderKey.unsorted, name: "Not in a folder", folder: nil)]
        let known = Set(crew.folders.map(\.id))
        let watched = sentinel.flatMap { sentinel in
            crew.folder(of: sentinel) ?? sentinel.spec.follows.flatMap(crew.helper(task:)).flatMap(crew.folder(of:))
        }
        return try places.compactMap { place in
            let keepers = crew.factKeepers.filter { crew.folder(of: $0)?.id == place.folder?.id }
            var scope = try scope(
                id: place.id, name: place.name, keepers: keepers,
                findings: sentinel != nil && watched?.id == place.folder?.id ? findings : [],
                assigned: place.folder == nil
                    ? assigned + gitlab.filter { !known.contains($0[GitLabTodos.folderField]) }
                    : gitlab.filter { $0[GitLabTodos.folderField] == place.id }, lens)
            scope.isPaused = place.folder?.isPaused == true
            return place.folder == nil && keepers.isEmpty && scope.isEmpty ? nil : scope
        }
    }

    private func scope(
        id: String, name: String, keepers: [HelperModel], findings: [Item], assigned: [Item], _ lens: Lens
    ) throws -> TodayScope {
        let facts = keepers.flatMap { lens.facts[$0.spec.task] ?? [] }
        var scope = TodayScope(id: id, name: name)
        scope.needs = Needs.pick(facts: facts + assigned, findings: findings, today: today, now: lens.now)
        guard let spec = lens.spec else { return scope }
        let lifecycle = spec.lifecycleOrNone
        let listed = facts.filter { $0.isListed(at: lens.now) }
        scope.people = group(facts, by: spec.memberField, lifecycle, lens.now)
        scope.projectGroups = group(facts, by: spec.labelField, lifecycle, lens.now)
        scope.team = try keepers.flatMap {
            try rows(spec.memberField, of: $0.machine, day: today, listed: listed, groups: scope.people)
        }
        scope.unsummarized = withoutSummary(
            facts.filter { $0.day == today }, spec, lifecycle, lens.now, summarized: Set(scope.team.map(\.subject)))
        scope.projects = try keepers.flatMap {
            try rows(spec.labelField, of: $0.machine, day: today, listed: listed, groups: scope.projectGroups)
        }
        return scope
    }

    private func recentCallFollowUps(now: Date) throws -> [Item] {
        let since = today.adding(days: 1 - Self.days)
        let recent = try store.queries.items(of: CallAction.task, since: since)
        let known = Set(recent.compactMap(\.id))
        let older = try store.queries.openCallActions().filter { $0.id.map { !known.contains($0) } ?? false }
        return (older + recent).filter { item in
            item.isListed(at: now) && (item.closed == nil || item.closed?.outcome == "done")
        }
    }

    private func recentFacts(of machine: Machine, lifecycle: HelperSpec.Lifecycle, since day: WorkDay) throws -> [Item]
    {
        let recent = try store.queries.items(of: machine.task, since: day)
        let open = try store.queries.openItems(of: machine.task, lifecycle: lifecycle)
        let known = Set(recent.compactMap(\.id))
        return recent + open.filter { $0.id.map { !known.contains($0) } ?? false }
    }

    private func group(_ facts: [Item], by field: String?, _ lifecycle: HelperSpec.Lifecycle, _ now: Date)
        -> [FactGroup]
    {
        field.map { FactGroups.make(facts, by: $0, lifecycle: lifecycle, now: now) } ?? []
    }

    private func rows(
        _ field: String?, of machine: Machine, day: WorkDay, listed: [Item], groups: [FactGroup]
    ) throws -> [SummaryRow] {
        guard let field else { return [] }
        let byID = Dictionary(listed.compactMap { item in item.id.map { ($0, item) } }, uniquingKeysWith: { a, _ in a })
        return try store.queries.summaries(day: day, task: machine.task, field: field).compactMap { summary in
            guard let line = summary.short, line.isShown(among: Set(byID.keys)) else { return nil }
            let open = groups.first { $0.name == summary.subject }?.open.count ?? 0
            return SummaryRow(summary: summary, line: line, facts: line.cites.compactMap { byID[$0] }, openCount: open)
        }
    }

    private func withoutSummary(
        _ facts: [Item], _ spec: HelperSpec, _ lifecycle: HelperSpec.Lifecycle, _ now: Date, summarized: Set<String>
    ) -> [FactGroup] {
        guard let field = spec.memberField else { return [] }
        return FactGroups.unsummarized(facts, by: field, lifecycle: lifecycle, summarized: summarized, now: now)
    }

    func summarizeIfMissing() async {
        let missing = crew.factKeepers.filter { !$0.isPaused && $0.hasMissingSummaries(on: today) }
        guard !isSummarizing, !daysAsked.contains(today), !missing.isEmpty else { return }
        daysAsked.insert(today)
        isSummarizing = true
        var isCurrent = true
        for helper in missing where !(await helper.summarize(today)) { isCurrent = false }
        isSummarizing = false
        refresh()
        if !isCurrent { problems.show("Could not summarize your day. Its facts are listed without a summary.") }
    }

    func perform(_ choice: FactChoice, on items: [Item], text: String) {
        if choice == .right {
            problems.attempt("save that", clearing: true) {
                for id in items.compactMap(\.id) { try store.mark(item: id, as: .confirmed) }
            }
            reloadMachines()
            return
        }
        let plan = plan(for: choice, items)
        guard !plan.isEmpty else { return }
        do {
            try store.apply(plan)
            undoable = Undo(plan: plan, text: text)
            reloadMachines()
        } catch {
            refresh()
            problems.report("save that", error)
        }
    }

    func undo() {
        guard let undoable else { return }
        do {
            try store.undo(undoable.plan)
            self.undoable = nil
            reloadMachines()
        } catch {
            refresh()
            problems.report("take that back", error)
        }
    }

    func isClosable(_ item: Item) -> Bool {
        guard factMachines.contains(where: { $0.task == item.task }) else { return true }
        return factMachines.first?.spec.lifecycle.map { $0.open.contains(item[$0.field]) } ?? false
    }

    func isDone(_ items: [Item]) -> Bool {
        let closable = items.filter(isClosable)
        return !closable.isEmpty && closable.allSatisfy { $0.closed != nil }
    }

    func reopen(_ items: [Item]) {
        let ids = items.filter { $0.closed != nil }.compactMap(\.id)
        guard !ids.isEmpty else { return }
        do {
            try store.undo([.done(outcome: "kept"): ids])
            undoable = nil
            reloadMachines()
        } catch {
            refresh()
            problems.report("reopen that", error)
        }
    }

    func title(of item: Item) -> String {
        if [CallAction.task, GitLabTodos.task, GitLabMergeRequests.task].contains(item.task) { return item["text"] }
        let field = crew.helper(task: item.task)?.spec.title
        return field.map { item[$0] } ?? item.quote
    }

    func dismissUndo() { undoable = nil }

    private func plan(for choice: FactChoice, _ items: [Item]) -> [ItemAction: [Int64]] {
        let ids = items.compactMap(\.id)
        switch choice {
        case .notRelevant: return ids.isEmpty ? [:] : [.notRelevant: ids]
        case .wrong: return ids.isEmpty ? [:] : [.wrong: ids]
        case .snooze(let day): return ids.isEmpty ? [:] : [.snooze(until: day): ids]
        case .done: return closing(items)
        case .right: return [:]
        }
    }

    private func closing(_ items: [Item]) -> [ItemAction: [Int64]] {
        let tasks = Set(factMachines.map(\.task))
        var plan = factMachines.first?.spec.lifecycle?.closing(items.filter { tasks.contains($0.task) }) ?? [:]
        plan.merge(DealAction.lifecycle.closing(items.filter { $0.task == DealAction.task })) { $0 + $1 }
        plan.merge(CallAction.lifecycle.closing(items.filter { $0.task == CallAction.task })) { $0 + $1 }
        plan.merge(GitLabTodos.lifecycle.closing(items.filter { $0.source == .gitlab })) { $0 + $1 }
        let assigned: Set<String> = [DealAction.task, CallAction.task, GitLabTodos.task, GitLabMergeRequests.task]
        let findings = items.filter { !tasks.contains($0.task) && !assigned.contains($0.task) && $0.closed == nil }
            .compactMap(\.id)
        if !findings.isEmpty { plan[.done(outcome: "handled")] = findings }
        return plan
    }

    func chatLines(around item: Item, reach: Int64 = 2) async throws -> [ChatLine] {
        guard item.citeFirst > 0, let helper = crew.helper(task: item.task) else {
            return []
        }
        return ChatLine.around(item, in: try await helper.source.evidence(on: item.day).lines, reach: reach)
    }

    private func reloadMachines() {
        for helper in crew.machines { helper.reload() }
        crew.machines.first?.itemsChanged()
    }
}
