import Foundation
import Testing
import WorkbenchCore

@testable import WorkbenchUI

struct TimeByProjectTests {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    private func block(_ project: String, from minute: Double, minutes: Double, state: Mark = .proposed) -> Item {
        var item = Item(
            task: HelperSpec.timeline.task, day: WorkDay(containing: start), scope: "", source: .screen,
            citeFirst: 1, citeLast: 1, start: start.addingTimeInterval(minute * 60),
            end: start.addingTimeInterval((minute + minutes) * 60), fields: ["task": "t", "project": project],
            quote: "q", run: RunID(1))
        item.state = state
        return item
    }

    @Test func blocksAddUpPerProjectLongestFirstAndAWrongBlockDoesNotCount() {
        let totals = TimeByProject.make([
            block("Workbench", from: 0, minutes: 250), block("Brave OTA", from: 260, minutes: 80),
            block("Workbench", from: 350, minutes: 120), block("", from: 480, minutes: 40),
            block("Lunch", from: 530, minutes: 60, state: .rejected), block("Blip", from: 600, minutes: 0.5),
        ])
        #expect(totals.map(\.name) == ["Workbench", "Brave OTA", "Other"])
        #expect(TimeByProject.line(totals) == "Workbench 6 h 10 m · Brave OTA 1 h 20 m · Other 40 m")
    }

    @Test func aLongListEndsWithTheRest() {
        let totals = (0..<6).map { (name: "P\($0)", seconds: TimeInterval(3600 - $0 * 60)) }
        #expect(TimeByProject.line(totals, limit: 2) == "P0 1 h · P1 59 m · others 3 h 46 m")
    }
}
