import SwiftUI
import WorkbenchCore

struct TaskListSection: View {
    let tasks: TaskList
    let model: TodayModel

    var body: some View {
        ForEach(tasks.sections, id: \.bucket) { section in
            TodaySection(section.bucket.title, count: section.rows.count) {
                if section.bucket == .quiet {
                    Text("No news on these for over a week. Mark done what is over; snooze what still matters.")
                        .textStyle(.callout).foregroundStyle(.supporting)
                }
                ForEach(section.rows) { TaskLine(row: $0, model: model).transition(.opacity) }
            }
        }
        if !tasks.waiting.isEmpty {
            TodaySection("Waiting on others", count: tasks.waiting.count) {
                ForEach(tasks.waiting) { TaskLine(row: $0, model: model).transition(.opacity) }
            }
        }
    }
}

struct TaskLine: View {
    let row: TaskRow
    let model: TodayModel
    @State private var showsSources = false
    @State private var showsHistory = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            FactLine(items: row.open, model: model, flag: row.reason.label, flagTone: row.reason.tone, row: row)
            if let closedIn = row.closedIn {
                Button("Closed in \(closedIn) · Mark done?") { model.markRowDone(row) }
                    .buttonStyle(.ghost).foregroundStyle(.linkText).textStyle(.callout)
                    .help("Another copy of this task was closed there. Click to close this one too.")
            }
            if !row.lead[Item.updatesField].isEmpty {
                DisclosureGroup(isExpanded: $showsHistory) {
                    if showsHistory {
                        ForEach(model.history(of: row.lead)) { item in
                            Text("\(item.day.description): \(model.title(of: item))")
                                .foregroundStyle(.supporting).textSelection(.enabled)
                        }
                    }
                } label: {
                    Text("Earlier").foregroundStyle(.supporting)
                }
                .textStyle(.callout)
            }
            if row.open.count + row.closed.count > 1 {
                DisclosureGroup(isExpanded: $showsSources) {
                    ForEach(row.open + row.closed) { item in
                        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                            Text("\(TaskLists.sourceName(item)): “\(item.quote)”")
                                .foregroundStyle(.supporting).textSelection(.enabled)
                            Spacer(minLength: Space.m)
                            Button("Not the same") { model.notSame(item, in: row) }.buttonStyle(.ghost)
                                .help("Show this one on its own and never merge it with the others again")
                        }
                    }
                } label: {
                    Text("Sources: \(row.sources.joined(separator: ", "))").foregroundStyle(.supporting)
                }
                .textStyle(.callout)
            }
        }
    }
}

extension TaskRow.Reason {
    var isEditable: Bool { self != .alert && self != .watch }

    var label: String {
        switch self {
        case .alert: "Alert"
        case .asks: "Asks you"
        case .promised: "You promised"
        case .due: "Due"
        case .yours: "Yours"
        case .waiting: "Waiting"
        case .watch: "Watch"
        }
    }

    var tone: Tone {
        switch self {
        case .alert: .bad
        case .asks, .promised, .due, .watch: .attention
        case .yours, .waiting: .neutral
        }
    }
}
