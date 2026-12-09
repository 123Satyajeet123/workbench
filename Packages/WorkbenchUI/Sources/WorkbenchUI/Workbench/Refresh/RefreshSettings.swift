import Foundation

struct RefreshSettings: Codable, Equatable {
    enum Interval: Int, Codable, CaseIterable {
        case fifteen = 15
        case thirty = 30
        case hour = 60
        case threeHours = 180
        case sixHours = 360
        case manual = 0

        var title: String {
            switch self {
            case .fifteen: "15 min"
            case .thirty: "30 min"
            case .hour: "1 hour"
            case .threeHours: "3 hours"
            case .sixHours: "6 hours"
            case .manual: "Manual only"
            }
        }
    }

    static let key = StateKey<RefreshSettings>.json("refresh")

    var interval: Interval = .hour
    var fromHour = 9
    var untilHour = 22

    var refreshesPerDay: Int {
        interval == .manual ? 0 : (max(0, untilHour - fromHour) * 60 + interval.rawValue - 1) / interval.rawValue
    }

    func isDue(at now: Date, lastRefreshed: Date?, calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: now)
        guard interval != .manual, (fromHour..<untilHour).contains(hour) else { return false }
        return lastRefreshed.map { now.timeIntervalSince($0) >= Double(interval.rawValue * 60) } ?? true
    }

    func nextRun(after lastRefreshed: Date?, now: Date, calendar: Calendar = .current) -> Date? {
        guard interval != .manual else { return nil }
        let earliest = max(now, lastRefreshed.map { $0.addingTimeInterval(Double(interval.rawValue * 60)) } ?? now)
        let hour = calendar.component(.hour, from: earliest)
        if (fromHour..<untilHour).contains(hour) { return earliest }
        guard let opening = calendar.date(bySettingHour: fromHour, minute: 0, second: 0, of: earliest) else {
            return nil
        }
        return hour < fromHour ? opening : calendar.date(byAdding: .day, value: 1, to: opening)
    }
}
