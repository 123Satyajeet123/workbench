import SwiftUI
import WorkbenchCore

struct FactLine: View {
    let items: [Item]
    let model: TodayModel
    var flag: String?
    var flagTone: Tone = .attention
    var row: TaskRow?

    init(item: Item, model: TodayModel, flag: String? = nil, flagTone: Tone = .attention) {
        self.init(items: [item], model: model, flag: flag, flagTone: flagTone)
    }

    init(items: [Item], model: TodayModel, flag: String? = nil, flagTone: Tone = .attention, row: TaskRow? = nil) {
        self.items = items
        self.model = model
        self.flag = flag
        self.flagTone = flagTone
        self.row = row
    }

    private var item: Item { row?.lead ?? items[0] }

    @State private var isOpen = false
    @State private var chat: [ChatLine]?
    @State private var chatProblem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                Button(action: toggle) {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        HStack(spacing: Space.s) {
                            if let flag {
                                Text(flag).textStyle(.caption, weight: .semibold).foregroundStyle(flagTone.color)
                            }
                            Text(model.title(of: item)).multilineTextAlignment(.leading)
                                .strikethrough(isDone, color: .secondary)
                                .foregroundStyle(isDone ? Color.supporting : .bodyText)
                        }
                        if !meta.isEmpty { Text(meta).textStyle(.callout).foregroundStyle(.supporting) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the message it came from")
                Spacer(minLength: Space.m)
                FactActions(items: items, summary: model.title(of: item), model: model, row: row)
            }
            if isOpen { source }
        }
        .padding(.vertical, Space.xs)
    }

    private var isDone: Bool { model.isDone(items) }

    private var meta: String {
        var people: [String] = []
        for person in items.map({ $0["person"] }) where !person.isEmpty && !people.contains(person) {
            people.append(person)
        }
        var parts = [people.formatted(.list(type: .and)), item["project"]].filter { !$0.isEmpty }
        let startsAt = row.map(\.startsAt) ?? item.startsAt
        let time = startsAt.map { ", \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
        if let due = row.map(\.due) ?? item.dueDay {
            parts.append("due \(due.start.formatted(.dateTime.weekday(.abbreviated).day().month()))\(time)")
        } else if let start = startsAt {
            parts.append("at \(start.formatted(date: .omitted, time: .shortened))")
        }
        if !item["reason"].isEmpty { parts.append(item["reason"]) }
        if let row { parts.append(row.sources.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var source: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("“\(item.quote)” · \(item.start.formatted(date: .abbreviated, time: .shortened))")
                .textStyle(.callout).foregroundStyle(.supporting).textSelection(.enabled)
            if item.citeFirst > 0 { chatLines }
        }
        .padding(.leading, Space.m)
    }

    @ViewBuilder private var chatLines: some View {
        if let chat {
            ForEach(chat) { line in
                Text("\(line.time.formatted(date: .omitted, time: .shortened))  \(line.text)")
                    .textStyle(.callout, weight: line.isCited ? .semibold : nil)
                    .foregroundStyle(line.isCited ? Color.primary : .supporting).textSelection(.enabled)
            }
            if chat.isEmpty {
                Text("This line is not in the chat any more.").textStyle(.callout).foregroundStyle(.supporting)
            }
        } else if let chatProblem {
            Text(chatProblem).textStyle(.callout).foregroundStyle(Tone.bad.color)
        } else {
            Button("See the chat line", systemImage: "bubble.left.and.text.bubble.right", action: loadChat)
                .buttonStyle(.ghost).textStyle(.callout)
        }
    }

    private func toggle() { isOpen.toggle() }

    private func loadChat() {
        Task {
            do {
                chat = try await model.chatLines(around: item)
            } catch {
                chatProblem = "Could not read the chat: \(error.localizedDescription)"
            }
        }
    }
}
