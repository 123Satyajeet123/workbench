import SwiftUI
import WorkbenchCore

struct RefreshSection: View {
    @Environment(Refresher.self) private var refresher
    @Environment(Crew.self) private var crew
    @Environment(RunsModel.self) private var runs

    var body: some View {
        @Bindable var refresher = refresher
        Section {
            Picker("Refresh every", selection: $refresher.settings.interval) {
                ForEach(RefreshSettings.Interval.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if refresher.settings.interval != .manual {
                Stepper(
                    "From \(hour(refresher.settings.fromHour))", value: $refresher.settings.fromHour,
                    in: 0...(refresher.settings.untilHour - 1))
                Stepper(
                    "Until \(hour(refresher.settings.untilHour))", value: $refresher.settings.untilHour,
                    in: (refresher.settings.fromHour + 1)...24)
            }
        } header: {
            Text("Refresh")
        } footer: {
            FormNote(
                "Each refresh reads what is new in every source set to Read on refresh, syncs GitLab and your calendar, and updates Now on Mochi. ⟳ on Mochi refreshes at any time."
            )
            if let estimate { FormNote(estimate) }
            if let problem = refresher.problems.text { FormNote(problem) }
        }
        .onAppear(perform: runs.refresh)
    }

    private var estimate: String? {
        guard refresher.settings.interval != .manual else { return nil }
        let readers = crew.machines.filter(\.watch.isOn).map(\.spec.task) + [Briefer.task]
        guard
            let cost = RefreshCost.perDay(
                runs: runs.runs, readers: readers, settings: refresher.settings, now: .now)
        else { return "No estimate yet: no reads in the last 7 days." }
        return
            "Up to about \(cost.formatted(.currency(code: "USD").precision(.fractionLength(2)))) a day, from the last 7 days of reads."
    }

    private func hour(_ hour: Int) -> String { String(format: "%02d:00", hour) }
}
