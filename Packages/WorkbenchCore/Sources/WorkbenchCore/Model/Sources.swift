public enum SourceKind: String, Codable, CaseIterable, Sendable {
    case screen
    case screenText = "screen_text"
    case files
    case typed
    case whatsapp
    case telegram
    case call
    case mail
    case calendar
    case web
    case gitlab
}

extension SourceKind {
    public static var captured: [SourceKind] { allCases.filter { $0 != .typed } }
}
