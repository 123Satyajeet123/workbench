import AppKit
import WorkbenchCore

enum CalendarHandoff {
    static let minutes = 30
    static let calendarApp = "com.apple.iCal"

    static func invite(_ item: Item, title: String, now: Date = .now) -> String? {
        guard let start = item.startsAt else { return nil }
        let who = item["person"].isEmpty ? "" : "\(item["person"]): "
        return CalendarInvite.ics(
            title: title, start: start, minutes: minutes, notes: "\(who)“\(item.quote)”\nFrom Mochi in Workbench",
            id: "item-\(item.id ?? 0)", now: now)
    }

    static func open(_ item: Item, title: String) throws {
        guard let text = invite(item, title: title) else { return }
        let file = FileManager.default.temporaryDirectory.appending(path: "Workbench event \(item.id ?? 0).ics")
        try text.write(to: file, atomically: true, encoding: .utf8)
        if let calendar = NSWorkspace.shared.urlForApplication(withBundleIdentifier: calendarApp) {
            NSWorkspace.shared.open([file], withApplicationAt: calendar, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(file)
        }
    }
}
