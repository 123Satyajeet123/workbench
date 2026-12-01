import Foundation
import LocalSources
import Synchronization
import Testing
import WorkbenchCore

@testable import MailReader

final class ScriptedServer: IMAPLink {
    let replies: [(command: String, reply: String)]
    let sent = Mutex<[String]>([])
    let queue = Mutex<[UInt8]>(Array("* OK IMAP ready\r\n".utf8))

    init(_ replies: [(command: String, reply: String)]) { self.replies = replies }

    func send(_ data: Data) async throws {
        let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        sent.withLock { $0.append(line) }
        let parts = line.split(separator: " ", maxSplits: 1)
        let tag = String(parts[0])
        let command = parts.count > 1 ? String(parts[1]) : ""
        let reply =
            replies.first { command.hasPrefix($0.command) }?.reply ?? "TAG BAD unknown"
        queue.withLock { $0 += Array(reply.replacingOccurrences(of: "TAG", with: tag).utf8) }
    }

    func receive() async throws -> Data {
        queue.withLock { queue in
            let chunk = Array(queue.prefix(7))
            queue.removeFirst(chunk.count)
            return Data(chunk)
        }
    }

    func close() {}
}

private let account = IMAPAccount(
    email: "kabir@murena.example", host: "mail.murena.example", port: 993, username: "kabir@murena.example")
private let mailOn = CapturePolicy(switches: [.mail: true])

private func message(_ from: String, _ subject: String, _ date: String, _ body: String, extra: String = "") -> String {
    "From: \(from)\r\nSubject: \(subject)\r\nDate: \(date)\r\nMessage-ID: <\(subject.hashValue)@x>\r\n\(extra)\r\n\(body)\r\n"
}

struct IMAPReaderTests {
    @Test func itLogsInListsMailboxesAndOpensNothingForWriting() async throws {
        let server = ScriptedServer([
            ("LOGIN", "TAG OK logged in\r\n"),
            (
                "LIST",
                "* LIST (\\HasNoChildren) \"/\" INBOX\r\n* LIST (\\Noselect \\HasChildren) \"/\" \"[Gmail]\"\r\n"
                    + "* LIST (\\HasNoChildren) \"/\" \"Clients/Acme\"\r\n* LIST () \"/\" {14}\r\n&AOk-t&AOk-/Q3\r\n"
                    + "TAG OK done\r\n"
            ),
            ("LOGOUT", "* BYE\r\nTAG OK bye\r\n"),
        ])
        let reader = IMAPReader(account: account, password: #"pa"ss\word"#, open: { _, _ in server })
        let boxes = try await reader.mailboxes(policy: mailOn)
        #expect(boxes.map(\.name) == ["INBOX", "Clients/Acme", "&AOk-t&AOk-/Q3"])
        #expect(boxes.last?.title == "été/Q3")
        let sent = server.sent.withLock { $0 }
        #expect(sent.first == #"w1 LOGIN "kabir@murena.example" "pa\"ss\\word""#)
    }

    @Test func aDaysMailIsFetchedReadOnlyWithoutBulkOrOtherDays() async throws {
        let ownMail = message(
            "Asha <asha@acme.example>", "Login API", "Wed, 25 Nov 2026 10:15:00 +0530", "Ships tonight.")
        let news = message(
            "Shop <news@shop.example>", "Sale", "Wed, 25 Nov 2026 11:00:00 +0530", "50% off",
            extra: "List-Unsubscribe: <mailto:u@shop.example>\r\n")
        let late = message("Raj <raj@hizen.example>", "Late", "Thu, 26 Nov 2026 09:00:00 +0530", "Tomorrow")
        func fetch(_ uid: Int, _ raw: String) -> String {
            "* \(uid) FETCH (UID \(uid) INTERNALDATE \"25-Nov-2026 10:15:00 +0530\" BODY[]<0> {\(raw.utf8.count)}\r\n\(raw))\r\n"
        }
        let server = ScriptedServer([
            ("LOGIN", "TAG OK\r\n"),
            ("EXAMINE \"INBOX\"", "* 3 EXISTS\r\nTAG OK [READ-ONLY] examined\r\n"),
            ("UID SEARCH", "* SEARCH 4 7 9\r\nTAG OK\r\n"),
            ("UID FETCH 4,7,9", fetch(4, ownMail) + fetch(7, news) + fetch(9, late) + "TAG OK\r\n"),
            ("LOGOUT", "TAG OK\r\n"),
        ])
        let reader = IMAPReader(account: account, password: "secret", open: { _, _ in server })
        let start = try #require(ISO8601DateFormatter().date(from: "2026-11-24T23:30:00Z"))
        let emails = try await reader.emails(
            in: ["INBOX"], from: start, to: start.addingTimeInterval(86400), policy: mailOn)
        #expect(emails.map(\.email.subject) == ["Login API"])
        #expect(emails.first?.uid == 4 && emails.first?.mailbox == "INBOX")
        let sent = server.sent.withLock { $0 }
        #expect(
            sent.contains { $0.contains("EXAMINE") } && !sent.contains { $0.contains("SELECT") || $0.contains("STORE") }
        )
        #expect(sent.contains { $0.contains("BODY.PEEK[]") }, "peeking keeps mail unread")
        #expect(sent.contains { $0.hasSuffix("UID SEARCH SINCE 24-Nov-2026 BEFORE 27-Nov-2026") })
    }

    @Test func aWrongPasswordSaysSo() async throws {
        let server = ScriptedServer([("LOGIN", "TAG NO [AUTHENTICATIONFAILED] Invalid credentials\r\n")])
        let reader = IMAPReader(account: account, password: "wrong", open: { _, _ in server })
        await #expect(throws: IMAPError.loginFailed("[AUTHENTICATIONFAILED] Invalid credentials")) {
            _ = try await reader.mailboxes(policy: mailOn)
        }
    }

    @Test func withMailSwitchedOffNothingConnects() async throws {
        let opened = Mutex(0)
        let reader = IMAPReader(
            account: account, password: "secret",
            open: { _, _ in
                opened.withLock { $0 += 1 }
                return ScriptedServer([])
            })
        await #expect(throws: ReadError.denied(.sourceSwitchedOff)) {
            _ = try await reader.mailboxes(policy: CapturePolicy())
        }
        #expect(opened.withLock { $0 } == 0)
    }
}
