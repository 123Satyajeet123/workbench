import Foundation
import Testing

@testable import WorkbenchUI

@Suite struct RefreshSettingsTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    @Test func theNextRefreshFollowsTheHours() {
        let hourly = RefreshSettings(interval: .hour)
        #expect(hourly.nextRun(after: at(20, 10), now: at(20, 10), calendar: calendar) == at(20, 11))
        #expect(hourly.nextRun(after: nil, now: at(20, 7), calendar: calendar) == at(20, 9), "before the hours")
        #expect(hourly.nextRun(after: at(20, 21), now: at(20, 21), calendar: calendar) == at(21, 9), "after the hours")
        #expect(hourly.nextRun(after: at(20, 8), now: at(20, 15), calendar: calendar) == at(20, 15), "overdue: now")
    }

    @Test func manualNeverComesDueAndHasNoNextRun() {
        let manual = RefreshSettings(interval: .manual)
        #expect(!manual.isDue(at: at(20, 12), lastRefreshed: nil, calendar: calendar))
        #expect(!manual.isDue(at: at(20, 12), lastRefreshed: at(18, 12), calendar: calendar))
        #expect(manual.nextRun(after: nil, now: at(20, 12), calendar: calendar) == nil)
    }

    @Test func eachIntervalComesDueAfterItsMinutesInsideTheHours() {
        for (interval, minutes) in [
            (RefreshSettings.Interval.fifteen, 15), (.thirty, 30), (.hour, 60), (.threeHours, 180), (.sixHours, 360),
        ] {
            let settings = RefreshSettings(interval: interval)
            let last = at(20, 9)
            let due = last.addingTimeInterval(Double(minutes * 60))
            #expect(
                !settings.isDue(at: due.addingTimeInterval(-60), lastRefreshed: last, calendar: calendar),
                "\(interval) not due a minute early")
            #expect(settings.isDue(at: due, lastRefreshed: last, calendar: calendar), "\(interval) due on time")
            #expect(settings.isDue(at: at(20, 9), lastRefreshed: nil, calendar: calendar), "never refreshed: due")
        }
        let hourly = RefreshSettings(interval: .hour)
        #expect(!hourly.isDue(at: at(20, 8, 59), lastRefreshed: nil, calendar: calendar), "before the hours")
        #expect(!hourly.isDue(at: at(20, 22), lastRefreshed: at(20, 12), calendar: calendar), "after the hours")
    }

    @Test func refreshesPerDayCountsTheWindow() {
        #expect(RefreshSettings(interval: .fifteen).refreshesPerDay == 52)
        #expect(RefreshSettings(interval: .hour).refreshesPerDay == 13)
        #expect(RefreshSettings(interval: .sixHours).refreshesPerDay == 3, "9, 15 and 21")
        #expect(RefreshSettings(interval: .threeHours).refreshesPerDay == 5, "9, 12, 15, 18 and 21")
        #expect(RefreshSettings(interval: .manual).refreshesPerDay == 0)
    }

    @Test func theIntervalsAndTheirTitles() {
        #expect(
            RefreshSettings().interval == .hour && RefreshSettings().fromHour == 9 && RefreshSettings().untilHour == 22)
        #expect(
            RefreshSettings.Interval.allCases.map(\.title)
                == ["15 min", "30 min", "1 hour", "3 hours", "6 hours", "Manual only"])
        #expect(RefreshSettings.key.name == "refresh")
    }

    @Test func aWatchSavedByTheOldBuildStillDecodes() throws {
        let old = #"{"isOn":true,"everyMinutes":60,"fromHour":9,"untilHour":22}"#
        #expect(try JSONDecoder().decode(WatchSchedule.self, from: Data(old.utf8)).isOn)
    }
}
