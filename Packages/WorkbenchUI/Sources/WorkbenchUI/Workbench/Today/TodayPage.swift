import SwiftUI
import WorkbenchCore

struct TodayBody: View {
    let model: TodayModel
    let brief: MorningBrief?
    var shown = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            ProblemSlotBanner(slot: model.problems)
            if let undo = model.undoable { UndoBar(undo: undo, model: model) }
            if model.isSummarizing {
                Label("Mochi is summarizing…", systemImage: "sparkles").textStyle(.callout).foregroundStyle(.supporting)
            }
            if model.isEmpty { Text("Nothing for today yet.").foregroundStyle(.supporting) }
            if model.scopes.isEmpty {
                needsYou(model.all)
                meetings
                fromCalls
                projects(model.all)
                team(model.all)
            } else if !shown.isEmpty, let scope = model.scope(shown) {
                folder(scope)
            } else {
                meetings
                fromCalls
                ForEach(model.scopes) { scope in
                    VStack(alignment: .leading, spacing: Space.l) {
                        FolderHeading(scope: scope)
                        folder(scope)
                    }
                    .padding(.top, Space.s)
                }
            }
            if let brief { YesterdayBrief(brief: brief) }
        }
        .animation(Motion.settle(reduceMotion: reduceMotion), value: model.revision)
    }

    @ViewBuilder private func folder(_ scope: TodayScope) -> some View {
        if scope.isEmpty {
            Text("Nothing in \(scope.name) yet.").foregroundStyle(.supporting)
        } else {
            needsYou(scope)
            projects(scope)
            team(scope)
        }
    }

    @ViewBuilder private func needsYou(_ scope: TodayScope) -> some View {
        ForEach(scope.tasks.sections, id: \.bucket) { section in
            TodaySection(section.bucket.title, count: section.rows.count) {
                ForEach(section.rows) { row in
                    FactLine(items: row.open, model: model, flag: label(row.reason), flagTone: tone(row.reason))
                        .transition(.opacity)
                }
            }
        }
        if !scope.tasks.waiting.isEmpty {
            TodaySection("Waiting on others", count: scope.tasks.waiting.count) {
                ForEach(scope.tasks.waiting) { row in
                    FactLine(items: row.open, model: model, flag: label(row.reason), flagTone: tone(row.reason))
                        .transition(.opacity)
                }
            }
        }
    }

    @ViewBuilder private var meetings: some View {
        if model.meetings.offersMeetings { MeetingsOffer(model: model) }
        if let refusal = model.meetings.refusal { PermissionNotice(message: refusal, pane: .calendars) }
        if !model.meetingCards.isEmpty { MeetingsSection(model: model) }
    }

    @ViewBuilder private var fromCalls: some View {
        if !model.callFollowUps.isEmpty {
            TodaySection("From calls", count: model.callFollowUps.filter { $0.closed == nil }.count) {
                ForEach(model.callFollowUps) { FactLine(item: $0, model: model).transition(.opacity) }
            }
        }
    }

    @ViewBuilder private func team(_ scope: TodayScope) -> some View {
        if !scope.team.isEmpty || !scope.unsummarized.isEmpty {
            TodaySection("Team") {
                ForEach(scope.team) { SummaryLineRow(row: $0, model: model, showsOpenCount: false) }
                ForEach(scope.unsummarized) { PersonFacts(group: $0, model: model) }
            }
        }
    }

    @ViewBuilder private func projects(_ scope: TodayScope) -> some View {
        if !scope.projects.isEmpty {
            TodaySection("Projects") {
                ForEach(scope.projects) { SummaryLineRow(row: $0, model: model, showsOpenCount: true) }
            }
        }
    }

    private func label(_ reason: TaskRow.Reason) -> String {
        switch reason {
        case .alert: "Alert"
        case .asks: "Asks you"
        case .promised: "You promised"
        case .due: "Due"
        case .yours: "Yours"
        case .waiting: "Waiting"
        case .watch: "Watch"
        }
    }

    private func tone(_ reason: TaskRow.Reason) -> Tone {
        switch reason {
        case .alert: .bad
        case .asks, .promised, .due, .watch: .attention
        case .yours, .waiting: .neutral
        }
    }
}

struct TodaySection<Content: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder let content: Content

    init(_ title: String, count: Int? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.count = count
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Text(title).textStyle(.title2, weight: .bold)
                if let count { Text("\(count)").foregroundStyle(.supporting) }
            }
            content
        }
    }
}

struct SummaryLineRow: View {
    let row: SummaryRow
    let model: TodayModel
    let showsOpenCount: Bool

    var body: some View {
        Fold {
            VStack(alignment: .leading, spacing: Space.xs) {
                ForEach(TodayModel.bundles(row.facts, key: TodayModel.copyKey), id: \.first?.id) { copies in
                    FactLine(items: copies, model: model).transition(.opacity)
                }
            }
            .padding(.leading, Space.s)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack(spacing: Space.s) {
                        Text(row.subject).fontWeight(.semibold)
                        if showsOpenCount, row.openCount > 0 {
                            Text("\(row.openCount) open").textStyle(.caption).foregroundStyle(.supporting)
                        }
                    }
                    Text(row.line.text).foregroundStyle(.supporting)
                }
                Spacer(minLength: Space.m)
                FactActions(items: row.facts, summary: row.subject, model: model)
            }
        }
        .transition(.opacity)
    }
}

struct PersonFacts: View {
    let group: FactGroup
    let model: TodayModel

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(group.name.isEmpty ? "No person named" : group.name).fontWeight(.semibold)
            ForEach(group.open + group.rest) { FactLine(item: $0, model: model).transition(.opacity) }
        }
    }
}

struct UndoBar: View {
    let undo: TodayModel.Undo
    let model: TodayModel

    var body: some View {
        HStack(spacing: Space.m) {
            Label(undo.text, systemImage: "arrow.uturn.backward.circle").lineLimit(1)
            Button("Undo", action: model.undo).buttonStyle(.ghost)
            Spacer()
            Button("Dismiss", action: model.dismissUndo).buttonStyle(.ghost)
        }
        .textStyle(.callout).foregroundStyle(Tone.attention.color)
    }
}

private struct YesterdayBrief: View {
    let brief: MorningBrief

    var body: some View {
        Fold("Yesterday's brief · \(brief.day)") {
            VStack(alignment: .leading, spacing: Space.s) {
                if !brief.headline.isEmpty { Text(brief.headline).textStyle(.headline) }
                ForEach(Array(brief.lines.enumerated()), id: \.offset) { _, line in
                    Text(line.text).foregroundStyle(.supporting)
                }
            }
            .padding(.top, Space.s)
        }
        .textStyle(.headline)
    }
}
