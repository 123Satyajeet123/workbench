import AppKit
import SwiftUI
import WorkbenchCore

struct FactActions: View {
    let items: [Item]
    let summary: String
    let model: TodayModel
    var row: TaskRow?
    @State private var isEditing = false

    var body: some View {
        HStack(spacing: Space.xs) {
            if model.isDone(items) {
                Button("Reopen", systemImage: "checkmark.circle.fill") { model.reopen(items) }
                    .foregroundStyle(Tone.good.color)
                    .help("Done. Click to reopen it")
            } else if items.contains(where: model.isClosable) {
                Button("Done", systemImage: "checkmark.circle") { act(.done, "Done") }
                    .help("Done: close it")
            }
            if let start = items.first?.startsAt, !model.isDone(items) {
                Button("Add to calendar", systemImage: "calendar.badge.plus") { addToCalendar() }
                    .help(
                        "Opens Calendar with this as an event at \(start.formatted(date: .abbreviated, time: .shortened)). You choose the calendar and confirm."
                    )
            }
            if let item = items.first, let link = URL(string: item["url"]), !item["url"].isEmpty {
                Button(item.source == .gitlab ? "Open in GitLab" : "Open link", systemImage: "arrow.up.right.square") {
                    NSWorkspace.shared.open(link)
                }
                .help(item["url"])
            }
            Menu("More", systemImage: "ellipsis.circle") {
                Menu("Snooze", systemImage: "clock") {
                    ForEach(Self.snoozes, id: \.title) { snooze in
                        Button(snooze.title) { act(.snooze(until: model.today.adding(days: snooze.days)), "Snoozed") }
                    }
                }
                if let row, row.reason.isEditable { Button("Edit…", systemImage: "pencil") { isEditing = true } }
                if let mine = items.first, mine.task == MyTasks.task {
                    Menu("Move to folder", systemImage: "folder") {
                        Button("No folder") { model.move(mine, toFolder: nil) }
                        ForEach(model.folders) { folder in
                            Button(folder.name) { model.move(mine, toFolder: folder.id) }
                        }
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { model.delete(mine) }
                } else {
                    Button("Right", systemImage: "hand.thumbsup") { act(.right, "Marked right") }
                    Button("Not relevant", systemImage: "eye.slash") { act(.notRelevant, "Hidden as not relevant") }
                    Button("Wrong", systemImage: "xmark.circle") { act(.wrong, "Hidden as wrong") }
                }
            }
            .menuIndicator(.hidden)
            .buttonStyle(.borderless)
        }
        .labelStyle(.iconOnly).buttonStyle(.ghost).fixedSize()
        .sheet(isPresented: $isEditing) {
            if let row { TaskEditSheet(row: row, model: model) }
        }
    }

    private static let snoozes: [(title: String, days: Int)] = [
        ("Until tomorrow", 1), ("For 3 days", 3), ("For a week", 7),
    ]

    private func addToCalendar() {
        guard let item = items.first else { return }
        do {
            try CalendarHandoff.open(item, title: summary)
        } catch {
            model.problems.report("open Calendar", error)
        }
    }

    private func act(_ choice: FactChoice, _ verb: String) {
        model.perform(choice, on: items, text: "\(verb): \(summary)")
    }
}
