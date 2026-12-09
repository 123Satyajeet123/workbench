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
    var tasks = TaskList()
    var team: [SummaryRow] = []
    var unsummarized: [FactGroup] = []
    var projects: [SummaryRow] = []
    var people: [FactGroup] = []
    var projectGroups: [FactGroup] = []

    var rows: [TaskRow] { tasks.sections.flatMap(\.rows) }
    var listed: Set<Int64> { Set((rows + tasks.waiting).flatMap { $0.open.compactMap(\.id) }) }

    var isEmpty: Bool { tasks.isEmpty && team.isEmpty && unsummarized.isEmpty && projects.isEmpty }
}

struct SinceLook: Equatable {
    var new: [TaskRow] = []
    var moved: [TaskRow] = []
    var closed: [Item] = []

    var isEmpty: Bool { new.isEmpty && moved.isEmpty && closed.isEmpty }

    var summary: String {
        [
            (new.count, "new"), (moved.count, "moved along"), (closed.count, "closed by what people said"),
        ].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
    }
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
    private(set) var sinceLook = SinceLook()
    let problems = ProblemSlot()
    var problem: String? { problems.text }
    private(set) var revision = 0

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let crew: Crew
    @ObservationIgnored private let deals: () -> [WorkObject]
    @ObservationIgnored let meetings: MeetingsModel
    @ObservationIgnored private var daysAsked: Set<WorkDay> = []
    @ObservationIgnored private var lookedAt: Date?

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

    var tasks: TaskList { all.tasks }
    var rows: [TaskRow] { all.rows }
    var listed: Set<Int64> { all.listed }
    var team: [SummaryRow] { all.team }
    var unsummarized: [FactGroup] { all.unsummarized }
    var projects: [SummaryRow] { all.projects }
    var people: [FactGroup] { all.people }
    var projectGroups: [FactGroup] { all.projectGroups }
    static let notSameKey = StateKey<[ItemPair]>.json("mochi.notSame")
    static let lookedKey = StateKey<Date>.json("today.looked")
    static let closedWindow = 7

    var folders: [Folder] { crew.folders }

    func row(containing id: Int64) -> TaskRow? {
        (all.rows + all.tasks.waiting).first { $0.open.contains { $0.id == id } }
    }

    func scope(_ id: String) -> TodayScope? { id.isEmpty ? all : scopes.first { $0.id == id } }

    var taskFolders: [TodayScope] { scopes.isEmpty ? [all] : scopes.filter { !$0.tasks.isEmpty } }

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

    func look() {
        problems.attempt("remember when you last looked", clearing: true) {
            lookedAt = try Self.lookedKey.load(from: store)
            try Self.lookedKey.save(store.clock(), to: store)
        }
        refresh()
    }

    func caughtUp() {
        let now = store.clock()
        problems.attempt("remember when you last looked", clearing: true) { try Self.lookedKey.save(now, to: store) }
        lookedAt = now
        refresh()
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
        let assigned = dealActions + callFollowUps + (try store.queries.openMyTasks()) + (try gitlabItems(now: now))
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
        let notSame = Set((try? Self.notSameKey.load(from: store)) ?? [])
        let known = Set(crew.folders.map(\.id))
        let place = { [crew] (item: Item) -> String in Self.folderKey(of: item, crew: crew, known: known) }
        let merging = Merging(folder: place, notSame: notSame)
        all = try scope(
            id: "", name: "All", keepers: crew.factKeepers, findings: findings, assigned: assigned, lens, merging)
        scopes = try folderScopes(sentinel: sentinel, findings: findings, assigned: assigned, lens, merging)
        sinceLook = try lookedAt.map { try changes(since: $0, now: now) } ?? SinceLook()
        buildMeetingCards()
    }

    private func changes(since looked: Date, now: Date) throws -> SinceLook {
        let found = try store.queries.changes(since: looked, of: factMachines.map(\.task))
        let fresh = (all.rows + all.tasks.waiting).filter { row in
            row.open.contains { $0.id.map(found.created.contains) ?? false }
        }
        let moved = { (row: TaskRow) in row.open.contains { !$0[Item.updatesField].isEmpty } }
        return SinceLook(
            new: fresh.filter { !moved($0) }, moved: fresh.filter(moved),
            closed: found.closed.filter { $0.forYou != .fyi && $0.isListed(at: now) })
    }

    private struct Merging {
        var folder: (Item) -> String
        var notSame: Set<ItemPair>
    }

    private func gitlabItems(now: Date) throws -> [Item] {
        let since = now.addingTimeInterval(-Double(Self.closedWindow) * 86_400)
        return try [GitLabTodos.task, GitLabMergeRequests.task].flatMap { task in
            try store.queries.openItems(
                of: task,
                lifecycle: GitLabTodos.task == task
                    ? GitLabTodos.lifecycle : GitLabMergeRequests.lifecycle)
                + store.queries.closedItems(of: task, from: since, to: now.addingTimeInterval(1))
        }
    }

    static func folderKey(of item: Item, crew: Crew, known: Set<String>) -> String {
        if item.source == .gitlab || item.task == MyTasks.task {
            let folder = item[MyTasks.folderField]
            return known.contains(folder) ? folder : ""
        }
        return crew.helper(task: item.task).flatMap(crew.folder(of:))?.id ?? ""
    }

    private struct Lens {
        var spec: HelperSpec?
        var facts: [String: [Item]]
        var now: Date
    }

    private func folderScopes(
        sentinel: HelperModel?, findings: [Item], assigned: [Item], _ lens: Lens, _ merging: Merging
    ) throws
        -> [TodayScope]
    {
        guard !crew.folders.isEmpty else { return [] }
        let places =
            crew.folders.map { (id: $0.id, name: $0.name, folder: Optional($0)) }
            + [(id: FolderKey.unsorted, name: "Not in a folder", folder: nil)]
        let watched = sentinel.flatMap { sentinel in
            crew.folder(of: sentinel) ?? sentinel.spec.follows.flatMap(crew.helper(task:)).flatMap(crew.folder(of:))
        }
        return try places.compactMap { place in
            let keepers = crew.factKeepers.filter { crew.folder(of: $0)?.id == place.folder?.id }
            var scope = try scope(
                id: place.id, name: place.name, keepers: keepers,
                findings: sentinel != nil && watched?.id == place.folder?.id ? findings : [],
                assigned: assigned.filter { merging.folder($0) == (place.folder?.id ?? "") }, lens, merging)
            scope.isPaused = place.folder?.isPaused == true
            return place.folder == nil && keepers.isEmpty && scope.isEmpty ? nil : scope
        }
    }

    private func scope(
        id: String, name: String, keepers: [HelperModel], findings: [Item], assigned: [Item], _ lens: Lens,
        _ merging: Merging
    ) throws -> TodayScope {
        let facts = keepers.flatMap { lens.facts[$0.spec.task] ?? [] }
        var scope = TodayScope(id: id, name: name)
        scope.tasks = TaskLists.make(
            facts + assigned, findings: findings, today: today, now: lens.now, folder: merging.folder,
            notSame: merging.notSame)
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
        return factMachines.first?.spec.lifecycle?.opens(item) ?? false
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
        if [CallAction.task, GitLabTodos.task, GitLabMergeRequests.task, MyTasks.task, DealAction.task].contains(
            item.task)
        {
            return item["text"]
        }
        let field = crew.helper(task: item.task)?.spec.title
        return field.map { item[$0] } ?? item.quote
    }

    func dismissUndo() { undoable = nil }

    func history(of item: Item) -> [Item] { (try? store.queries.history(of: item)) ?? [] }

    @discardableResult
    func addTask(_ input: String, folder: String?) -> Bool {
        let task = QuickTask.parse(input, now: store.clock())
        var added = false
        problems.attempt("add that task", clearing: true) { added = try store.addTask(task, folder: folder) != nil }
        refresh()
        return added
    }

    func edit(_ row: TaskRow, to edit: ItemEdit, changing fields: Set<String>) {
        problems.attempt("save the edit", clearing: true) {
            for item in row.open {
                guard let id = item.id else { continue }
                let change = ItemEdit(
                    text: fields.contains("text") ? edit.text : title(of: item),
                    due: fields.contains("eta") ? edit.due : item.dueDay,
                    at: fields.contains("at") ? edit.at : item["at"].cleaned)
                try store.edit(item: id, to: change)
            }
        }
        reloadMachines()
        refresh()
    }

    func delete(_ item: Item) {
        guard item.task == MyTasks.task, let id = item.id else { return }
        let plan: [ItemAction: [Int64]] = [.done(outcome: "dropped"): [id]]
        do {
            try store.apply(plan)
            undoable = Undo(plan: plan, text: "Deleted: \(title(of: item))")
            reloadMachines()
        } catch {
            refresh()
            problems.report("delete that task", error)
        }
    }

    func move(_ item: Item, toFolder folder: String?) {
        guard item.task == MyTasks.task, let id = item.id else { return }
        problems.attempt("move that task", clearing: true) { try store.moveTask(id, toFolder: folder) }
        refresh()
    }

    func notSame(_ item: Item, in row: TaskRow) {
        guard let id = item.id else { return }
        let others = (row.open + row.closed).compactMap(\.id).filter { $0 != id }
        problems.attempt("split that task", clearing: true) {
            let saved = (try Self.notSameKey.load(from: store)) ?? []
            try Self.notSameKey.save(Array(Set(saved + others.map { ItemPair(id, $0) })), to: store)
        }
        refresh()
    }

    func markRowDone(_ row: TaskRow) { perform(.done, on: row.open, text: "Done") }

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
        plan.merge(MyTasks.lifecycle.closing(items.filter { $0.task == MyTasks.task })) { $0 + $1 }
        let assigned: Set<String> = [
            DealAction.task, CallAction.task, GitLabTodos.task, GitLabMergeRequests.task, MyTasks.task,
        ]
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
