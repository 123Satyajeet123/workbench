import SwiftUI
import WorkbenchCore

struct MochiPage: View {
    @Environment(TodayModel.self) private var today
    @Environment(IdentityModel.self) private var identity
    @AppStorage(FolderKey.shown) private var shown = ""

    var body: some View {
        Page(
            intro: .mochi,
            title: identity.identity.greeting(), subtitle: Date.now.formatted(date: .complete, time: .omitted),
            look: SidebarSelection.mochi.look
        ) {
            TimeToday()
            NowCard()
            QuestionCard()
            FolderPicker(shown: $shown)
            QuickAdd(shown: shown)
            TodayBody(model: today, shown: shown)
        }
        .onAppear(perform: today.look)
        .task { await today.refreshMeetings() }
        .task(id: today.today) { await today.summarizeIfMissing() }
    }
}

struct TimelinePage: View {
    @Environment(Crew.self) private var crew

    var body: some View {
        Page(intro: .timeline, title: SidebarSelection.timeline.title, subtitle: SidebarSelection.timeline.role) {
            if let timeline = crew.timeline {
                HStack {
                    Spacer()
                    DayStepper(day: timeline.day, today: timeline.today, show: timeline.show)
                }
                HelperContent(model: timeline)
            } else {
                Text("The timeline reader is missing.").foregroundStyle(.supporting)
            }
        }
    }
}

enum TimeByProject {
    static let other = "Other"

    static func make(_ blocks: [Item], field: String = "project") -> [(name: String, seconds: TimeInterval)] {
        let totals = Dictionary(
            blocks.filter { $0.state != .rejected }.map { block in
                (block[field].cleaned ?? other, max(0, block.end.timeIntervalSince(block.start)))
            }, uniquingKeysWith: +)
        return totals.filter { $0.value >= 60 }.map { (name: $0.key, seconds: $0.value) }
            .sorted { $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.name < $1.name }
    }

    static func line(_ totals: [(name: String, seconds: TimeInterval)], limit: Int = 4) -> String {
        let shown = totals.prefix(limit).map { "\($0.name) \(duration($0.seconds))" }
        let rest = totals.dropFirst(limit).reduce(0) { $0 + $1.seconds }
        return (shown + (rest >= 60 ? ["others \(duration(rest))"] : [])).joined(separator: " · ")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "\(minutes) m" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) m"
    }
}

private struct TimeToday: View {
    @Environment(Crew.self) private var crew
    @Environment(CaptureSettings.self) private var capture
    @Environment(Navigation.self) private var navigation

    var body: some View {
        if let timeline = crew.timeline, capture.isOn(.screen) {
            let totals = TimeByProject.make(timeline.items(on: timeline.today))
            HStack(spacing: Space.s) {
                Image(systemName: "clock").foregroundStyle(.supporting)
                if totals.isEmpty {
                    Text("Time by project shows here once your timeline is read.").foregroundStyle(.supporting)
                    Button(timeline.phase == .reading ? "Reading…" : "Read now") { Task { await timeline.read() } }
                        .buttonStyle(.ghost).foregroundStyle(.linkText).disabled(timeline.phase == .reading)
                } else {
                    Text("Today · \(TimeByProject.line(totals))").lineLimit(1)
                    Spacer(minLength: Space.s)
                    Button("Timeline") { navigation.requested = .timeline }.buttonStyle(.ghost)
                        .foregroundStyle(.linkText)
                }
            }
            .textStyle(.callout)
        }
    }
}

private struct QuestionCard: View {
    @Environment(ReviewModel.self) private var review

    var body: some View {
        if let item = review.question {
            Card(
                title: "\(review.name(of: item)) asks: is this right?",
                icon: { review.helper(for: item).map { Mascot(look: .of($0.machine), size: 22) } },
                content: {
                    HStack(alignment: .top, spacing: Space.m) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text(title(of: item)).fontWeight(.medium)
                            Text("“\(item.quote)”").textStyle(.callout).foregroundStyle(.supporting)
                                .textSelection(.enabled)
                        }
                        Spacer(minLength: Space.m)
                        MarkButtons(state: item.state) { review.answer(item, $0) }
                    }
                    Text(Self.why).textStyle(.caption).foregroundStyle(.supporting)
                })
        }
    }

    private static let why =
        "Picked at random from its last reading. Your answer is how Workbench measures how right it is."

    private func title(of item: Item) -> String {
        review.helper(for: item).map { item[$0.spec.title] } ?? item.quote
    }
}

struct NowCard: View {
    @Environment(MochiModel.self) private var mochi
    @Environment(Refresher.self) private var refresher
    @Environment(TodayModel.self) private var today

    var body: some View {
        Card(title: title, symbol: "sun.horizon") {
            if let now = mochi.now {
                Text(now.headline).textStyle(.headline)
                ForEach(Array(now.lines.enumerated()), id: \.offset) { _, line in
                    Label(
                        line.basis == .inferred ? "\(line.text) (inferred)" : line.text, systemImage: symbol(line.kind)
                    )
                    .foregroundStyle(line.kind == .stuck || line.kind == .ask ? Tone.attention.color : .primary)
                    .help("From \(line.cites.count) item\(line.cites.count == 1 ? "" : "s") your machines found.")
                }
            } else {
                Text("Press ⟳ and Mochi reads your sources and writes where things stand.")
                    .foregroundStyle(.supporting)
            }
            if !today.sinceLook.isEmpty {
                Text(today.sinceLook.summary).textStyle(.callout).foregroundStyle(.supporting)
            }
            if let problem = mochi.nowProblem { Text(problem).textStyle(.callout).foregroundStyle(.supporting) }
        }
        .overlay(alignment: .topTrailing) {
            Button {
                Task { await refresher.refresh() }
            } label: {
                if refresher.isRefreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.ghost)
            .disabled(refresher.isRefreshing)
            .help("Refresh now")
            .padding(Space.m)
        }
    }

    private var title: String { Self.title(lastRefreshed: refresher.lastRefreshed, now: .now) }

    static func title(lastRefreshed: Date?, now: Date) -> String {
        guard let lastRefreshed else { return "Now · not refreshed yet" }
        let isToday = Calendar.current.isDate(lastRefreshed, inSameDayAs: now)
        return "Now · refreshed \(lastRefreshed.formatted(date: isToday ? .omitted : .abbreviated, time: .shortened))"
    }

    private func symbol(_ kind: NowBrief.Line.Kind) -> String {
        switch kind {
        case .ask: "person.wave.2"
        case .happened: "checkmark.circle"
        case .stuck: "exclamationmark.triangle"
        case .next: "arrow.right.circle"
        }
    }
}
