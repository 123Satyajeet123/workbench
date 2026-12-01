import Foundation
import LocalSources
import WorkbenchCore

public struct IMAPAccount: Codable, Sendable, Equatable {
    public var email: String
    public var host: String
    public var port: Int
    public var username: String

    public init(email: String, host: String, port: Int = 993, username: String) {
        self.email = email
        self.host = host
        self.port = port
        self.username = username
    }
}

public struct Mailbox: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var name: String
    public var title: String

    public var id: String { name }

    public init(name: String) {
        self.name = name
        title = Self.title(of: name)
    }

    static func title(of name: String) -> String {
        var out = ""
        var index = name.startIndex
        while index < name.endIndex {
            guard name[index] == "&" else {
                out.append(name[index])
                index = name.index(after: index)
                continue
            }
            let end = name[index...].firstIndex(of: "-") ?? name.endIndex
            let chunk = name[name.index(after: index)..<end]
            if chunk.isEmpty {
                out += "&"
            } else {
                var base64 = chunk.replacingOccurrences(of: ",", with: "/")
                base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
                if let data = Data(base64Encoded: base64), let text = String(data: data, encoding: .utf16BigEndian) {
                    out += text
                }
            }
            index = end < name.endIndex ? name.index(after: end) : end
        }
        return out
    }
}

public struct ReadEmail: Sendable, Equatable {
    public var uid: UInt32
    public var mailbox: String
    public var receivedAt: Date
    public var email: Email

    public var sentAt: Date { email.date ?? receivedAt }
}

public enum IMAPError: Error, Equatable, LocalizedError {
    case unreachable(String)
    case loginFailed(String)
    case refused(String)
    case closed
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .unreachable(let why): "The mail server could not be reached: \(why)"
        case .loginFailed(let why):
            "The mail server did not accept the address and password (\(why)). Many providers need an app password made in their security settings."
        case .refused(let why): "The mail server refused: \(why)"
        case .closed: "The mail server closed the connection."
        case .timedOut: "The mail server did not answer in time."
        }
    }
}

public typealias IMAPOpener = @Sendable (IMAPAccount, CapturePolicy) async throws -> any IMAPLink

public struct IMAPReader: Sendable {
    public static let bodyLimit = 65_536
    static let batch = 50

    let account: IMAPAccount
    let password: String
    let open: IMAPOpener

    public init(account: IMAPAccount, password: String, open: @escaping IMAPOpener = TLSLink.open) {
        self.account = account
        self.password = password
        self.open = open
    }

    public func mailboxes(policy: CapturePolicy) async throws -> [Mailbox] {
        try await session(policy: policy) { session in
            try await session.run(#"LIST "" "*""#).compactMap { response -> Mailbox? in
                let values = IMAPValue.parse(response)
                guard values.count >= 5, values[1] == .atom("LIST"), case .list(let flags) = values[2],
                    let name = values[4].text
                else { return nil }
                let closed = flags.contains { [.atom("\\Noselect"), .atom("\\NonExistent")].contains($0) }
                return closed ? nil : Mailbox(name: name)
            }
        }
    }

    public func emails(in mailboxes: [String], from start: Date, to end: Date, policy: CapturePolicy, limit: Int = 200)
        async throws -> [ReadEmail]
    {
        try await session(policy: policy) { session in
            var found: [ReadEmail] = []
            for mailbox in mailboxes {
                _ = try await session.run("EXAMINE \(Self.quoted(mailbox))")
                let since = Self.day(start.addingTimeInterval(-86_400))
                let before = Self.day(end.addingTimeInterval(86_400))
                let uids = try await session.run("UID SEARCH SINCE \(since) BEFORE \(before)").flatMap { response in
                    IMAPValue.parse(response).dropFirst(2).compactMap { $0.text.flatMap { UInt32($0) } }
                }
                for chunk in stride(from: 0, to: uids.count, by: Self.batch).map({
                    uids[$0..<min($0 + Self.batch, uids.count)]
                }) {
                    let list = chunk.map(String.init).joined(separator: ",")
                    let responses = try await session.run(
                        "UID FETCH \(list) (UID INTERNALDATE BODY.PEEK[]<0.\(Self.bodyLimit)>)")
                    found += responses.compactMap { Self.read($0, in: mailbox) }.filter {
                        !$0.email.isBulk && $0.sentAt >= start && $0.sentAt < end
                    }
                }
            }
            return Array(found.sorted { $0.sentAt < $1.sentAt }.prefix(limit))
        }
    }

    private func session<Result>(policy: CapturePolicy, _ work: (IMAPSession) async throws -> Result) async throws
        -> Result
    {
        try MailGate.check(policy)
        let link = try await open(account, policy)
        defer { link.close() }
        let session = IMAPSession(link: link)
        try await session.start()
        do {
            _ = try await session.run("LOGIN \(Self.quoted(account.username)) \(Self.quoted(password))")
        } catch IMAPError.refused(let why) {
            throw IMAPError.loginFailed(why)
        }
        let result = try await work(session)
        _ = try? await session.run("LOGOUT")
        return result
    }

    static func read(_ response: [IMAPSegment], in mailbox: String) -> ReadEmail? {
        let values = IMAPValue.parse(response)
        guard values.count >= 4, values[2] == .atom("FETCH"), case .list(let items) = values[3] else { return nil }
        var uid: UInt32?
        var received: Date?
        var raw: Data?
        for index in stride(from: 0, to: items.count - 1, by: 2) {
            guard case .atom(let key) = items[index] else { continue }
            switch key.uppercased() {
            case "UID": uid = items[index + 1].text.flatMap { UInt32($0) }
            case "INTERNALDATE": received = items[index + 1].text.flatMap(internalDate)
            default: if key.uppercased().hasPrefix("BODY[") { raw = items[index + 1].data }
            }
        }
        guard let uid, let raw else { return nil }
        let email = Email(raw: raw)
        guard let at = received ?? email.date else { return nil }
        return ReadEmail(uid: uid, mailbox: mailbox, receivedAt: at, email: email)
    }

    static func quoted(_ text: String) -> String {
        let clean = text.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        return "\"" + clean.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            + "\""
    }

    static func day(_ date: Date) -> String { formatter("d-MMM-yyyy").string(from: date) }

    static func internalDate(_ text: String) -> Date? {
        formatter("d-MMM-yyyy HH:mm:ss Z").date(from: text.trimmingCharacters(in: .whitespaces))
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = format
        return formatter
    }
}

enum IMAPSegment: Equatable {
    case text(String)
    case literal(Data)
}

final class IMAPSession {
    private let link: any IMAPLink
    private var buffer: [UInt8] = []
    private var count = 0

    init(link: any IMAPLink) { self.link = link }

    func start() async throws {
        guard case .text(let line)? = try await response().first, line.hasPrefix("* OK") || line.hasPrefix("* PREAUTH")
        else { throw IMAPError.closed }
    }

    func run(_ command: String) async throws -> [[IMAPSegment]] {
        count += 1
        let tag = "w\(count)"
        try await link.send(Data("\(tag) \(command)\r\n".utf8))
        var untagged: [[IMAPSegment]] = []
        while true {
            let response = try await response()
            guard case .text(let first)? = response.first else { continue }
            if first.hasPrefix("\(tag) ") {
                let status = first.dropFirst(tag.count + 1)
                if status.hasPrefix("OK") { return untagged }
                throw IMAPError.refused(status.drop { $0 != " " }.trimmingCharacters(in: .whitespaces))
            }
            if first.hasPrefix("*") { untagged.append(response) }
        }
    }

    private func response() async throws -> [IMAPSegment] {
        var segments: [IMAPSegment] = []
        while true {
            let line = try await self.line()
            if let match = line.firstMatch(of: #/\{(\d+)\}$/#), let size = Int(match.1) {
                segments.append(.text(String(line[..<match.range.lowerBound])))
                segments.append(.literal(try await bytes(size)))
                continue
            }
            segments.append(.text(line))
            return segments
        }
    }

    private func line() async throws -> String {
        while true {
            if let end = buffer.indices.dropLast().first(where: { buffer[$0] == 13 && buffer[$0 + 1] == 10 }) {
                let line = MIME.latin(Data(buffer[..<end]))
                buffer.removeFirst(end + 2)
                return line
            }
            try await fill()
        }
    }

    private func bytes(_ size: Int) async throws -> Data {
        while buffer.count < size { try await fill() }
        let data = Data(buffer.prefix(size))
        buffer.removeFirst(size)
        return data
    }

    private func fill() async throws {
        let data = try await link.receive()
        guard !data.isEmpty else { throw IMAPError.closed }
        buffer += data
    }
}

indirect enum IMAPValue: Equatable {
    case atom(String)
    case string(Data)
    case list([IMAPValue])

    var text: String? {
        switch self {
        case .atom(let atom): atom == "NIL" ? nil : atom
        case .string(let data): String(data: data, encoding: .utf8) ?? MIME.latin(data)
        case .list: nil
        }
    }

    var data: Data? {
        switch self {
        case .string(let data): data
        case .atom(let atom): atom == "NIL" ? nil : Data(atom.utf8)
        case .list: nil
        }
    }

    static func parse(_ segments: [IMAPSegment]) -> [IMAPValue] {
        var stack: [[IMAPValue]] = [[]]
        func add(_ value: IMAPValue) { stack[stack.count - 1].append(value) }
        for segment in segments {
            switch segment {
            case .literal(let data): add(.string(data))
            case .text(let text):
                var index = text.startIndex
                while index < text.endIndex {
                    let character = text[index]
                    switch character {
                    case " ":
                        index = text.index(after: index)
                    case "(":
                        stack.append([])
                        index = text.index(after: index)
                    case ")":
                        if stack.count > 1 { add(.list(stack.removeLast())) }
                        index = text.index(after: index)
                    case "\"":
                        var value = ""
                        index = text.index(after: index)
                        while index < text.endIndex, text[index] != "\"" {
                            if text[index] == "\\", text.index(after: index) < text.endIndex {
                                index = text.index(after: index)
                            }
                            value.append(text[index])
                            index = text.index(after: index)
                        }
                        add(.string(MIME.bytes(value)))
                        if index < text.endIndex { index = text.index(after: index) }
                    default:
                        var atom = ""
                        var depth = 0
                        while index < text.endIndex {
                            let next = text[index]
                            if depth == 0, next == " " || next == "(" || next == ")" || next == "\"" { break }
                            if next == "[" { depth += 1 }
                            if next == "]" { depth = max(0, depth - 1) }
                            atom.append(next)
                            index = text.index(after: index)
                        }
                        add(.atom(atom))
                    }
                }
            }
        }
        while stack.count > 1 { add(.list(stack.removeLast())) }
        return stack[0]
    }
}
