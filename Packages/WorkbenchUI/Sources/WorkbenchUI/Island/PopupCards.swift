import Foundation
import WorkbenchCore

enum PopupCard: Equatable, Identifiable {
    case recording(label: String, since: Date)
    case offer(service: String)
    case meeting(Meeting)

    var id: String {
        switch self {
        case .recording: "recording"
        case .offer: "offer"
        case .meeting(let meeting): "meeting:\(meeting.id)"
        }
    }
}

enum PopupCards {
    static let joinBefore: TimeInterval = 60
    static let joinAfter: TimeInterval = 5 * 60

    static func make(
        recording: Recording?, offer: String?, meetings: [Meeting], dismissed: Set<String>, now: Date
    ) -> [PopupCard] {
        var cards: [PopupCard] = []
        if let recording {
            cards.append(.recording(label: recording.source.label, since: recording.startedAt))
        } else if let offer {
            cards.append(.offer(service: offer))
        }
        let due = meetings.filter { meeting in
            meeting.joinURL != nil && !dismissed.contains(PopupCard.meeting(meeting).id)
                && now >= meeting.start.addingTimeInterval(-joinBefore)
                && now < meeting.start.addingTimeInterval(joinAfter) && !(recording != nil && now >= meeting.start)
        }
        return cards + due.sorted { $0.start < $1.start }.map(PopupCard.meeting)
    }

    static func when(_ meeting: Meeting, at now: Date) -> String {
        let seconds = meeting.start.timeIntervalSince(now)
        if seconds > 30 { return "In \(max(1, Int((seconds / 60).rounded()))) min" }
        if seconds > -60 { return "Now" }
        return "Started \(Int((-seconds / 60).rounded())) min ago"
    }

    static func isSoon(_ meeting: Meeting, at now: Date) -> Bool { meeting.start.timeIntervalSince(now) <= 60 }

    static func detail(_ meeting: Meeting) -> String {
        let names = meeting.guests.map { $0.name.isEmpty ? $0.email : $0.name }.filter { !$0.isEmpty }
        let more = names.count > 2 ? " +\(names.count - 2)" : ""
        let people = names.isEmpty ? nil : "with " + names.prefix(2).joined(separator: ", ") + more
        return [meeting.joinService, people].compactMap { $0 }.joined(separator: " · ")
    }
}
