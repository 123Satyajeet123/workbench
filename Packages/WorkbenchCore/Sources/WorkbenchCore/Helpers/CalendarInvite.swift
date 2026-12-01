import Foundation

public enum CalendarInvite {
    public static func ics(title: String, start: Date, minutes: Int, notes: String, id: String, now: Date) -> String {
        let lines = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Workbench//Mochi//EN", "BEGIN:VEVENT", "UID:\(id)@workbench",
            "DTSTAMP:\(stamp(now))", "DTSTART:\(stamp(start))",
            "DTEND:\(stamp(start.addingTimeInterval(Double(minutes) * 60)))", "SUMMARY:\(escape(title))",
            "DESCRIPTION:\(escape(notes))", "END:VEVENT", "END:VCALENDAR",
        ]
        return lines.map { $0 + "\r\n" }.joined()
    }

    public static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}
