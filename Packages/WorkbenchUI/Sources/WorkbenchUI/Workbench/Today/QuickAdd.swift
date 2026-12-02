import SwiftUI
import WorkbenchCore

struct QuickAdd: View {
    let shown: String
    @Environment(TodayModel.self) private var today
    @Environment(Navigation.self) private var navigation
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "plus.circle").foregroundStyle(.supporting)
            TextField("Add a task", text: $text, prompt: Text("Add a task…  such as “call Ravi tomorrow 5pm”"))
                .textFieldStyle(.plain).focused($isFocused).onSubmit(add)
        }
        .onChange(of: navigation.focusesQuickAdd, initial: true) { _, wants in
            guard wants else { return }
            isFocused = true
            navigation.focusesQuickAdd = false
        }
    }

    private func add() {
        guard text.cleaned != nil else { return }
        if today.addTask(text, folder: Self.folder(for: shown, among: Set(today.scopes.map(\.id)))) { text = "" }
    }

    static func folder(for shown: String, among scopes: Set<String>) -> String? {
        shown.isEmpty || shown == FolderKey.unsorted || !scopes.contains(shown) ? nil : shown
    }
}

struct TaskEditSheet: View {
    let row: TaskRow
    let model: TodayModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var hasDue = false
    @State private var due = Date()
    @State private var hasTime = false
    @State private var time = Date()
    @State private var start: ItemEdit?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text("Edit task").textStyle(.title2, weight: .bold)
            TextField("Task", text: $text).textFieldStyle(.roundedBorder)
            HStack {
                Toggle("Due", isOn: $hasDue)
                if hasDue { DatePicker("Due", selection: $due, displayedComponents: .date).labelsHidden() }
            }
            HStack {
                Toggle("At", isOn: $hasTime)
                if hasTime { DatePicker("At", selection: $time, displayedComponents: .hourAndMinute).labelsHidden() }
            }
            if row.open.count > 1 {
                Text("This changes all \(row.open.count) copies of the task.").foregroundStyle(.supporting)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(.primary).keyboardShortcut(.defaultAction)
                    .disabled(text.cleaned == nil)
            }
        }
        .padding(Space.l)
        .frame(width: 420)
        .onAppear(perform: fill)
    }

    private func fill() {
        text = model.title(of: row.lead)
        due = Self.noon(of: row.due?.start ?? Date())
        hasDue = row.due != nil
        if let starts = row.startsAt {
            hasTime = true
            time = starts
        }
        start = ItemEdit(text: model.title(of: row.lead), due: row.due, at: row.startsAt.map(Self.clock))
    }

    static func clock(_ time: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private var current: ItemEdit {
        ItemEdit(
            text: text, due: hasDue ? WorkDay(containing: Self.noon(of: due)) : nil,
            at: hasTime ? Self.clock(time) : nil)
    }

    static func noon(of date: Date) -> Date {
        Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date
    }

    private func save() {
        let edit = current
        var changing: Set<String> = []
        if edit.text != start?.text { changing.insert("text") }
        if edit.due != start?.due { changing.insert("eta") }
        if edit.at != start?.at { changing.insert("at") }
        if !changing.isEmpty { model.edit(row, to: edit, changing: changing) }
        dismiss()
    }
}
