import Foundation
import WorkbenchCore

struct NudgeSchedule: Codable, Equatable {
    var isOn = false
    var hour = 21
    var minute = 30

    func isDue(at now: Date, lastSent: WorkDay?, calendar: Calendar = .current) -> Bool {
        let day = WorkDay(containing: now, calendar: calendar)
        guard isOn, lastSent != day, let time = time(on: day, calendar: calendar) else { return false }
        return now >= time
    }

    func time(on day: WorkDay, calendar: Calendar = .current) -> Date? {
        let midnight = calendar.startOfDay(for: day.start)
        let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: midnight)
        return time.flatMap { $0 < day.start ? calendar.date(byAdding: .day, value: 1, to: $0) : $0 }
    }
}

struct WatchSchedule: Codable, Equatable {
    var isOn = false

    static func standard(for source: HelperSpec.Source) -> WatchSchedule {
        WatchSchedule(isOn: source == .whatsappChat || source == .telegramChat || source == .screenSessions)
    }
}
