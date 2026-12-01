import CaptureService
import Foundation
import MailReader
import Synchronization
import Testing
import WorkbenchCore

@testable import WorkbenchUI

private final class FakeMailServer: IMAPLink {
    let replies: [(command: String, reply: String)]
    let sent = Mutex<[String]>([])
    let queue = Mutex<[UInt8]>([])

    init(_ replies: [(command: String, reply: String)]) { self.replies = replies }

    func send(_ data: Data) async throws {
        let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        sent.withLock { $0.append(line) }
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let reply = replies.first { parts.count > 1 && parts[1].hasPrefix($0.command) }?.reply ?? "TAG OK\r\n"
        queue.withLock { $0 += Array(reply.replacingOccurrences(of: "TAG", with: parts[0]).utf8) }
    }

    func receive() async throws -> Data {
        queue.withLock { queue in
            defer { queue = [] }
            return Data(queue)
        }
    }

    func close() {}

    func greet() -> Self {
        queue.withLock { $0 = Array("* OK ready\r\n".utf8) }
        return self
    }
}

@MainActor struct IMAPSourceTests {
    private let noon: Date = {
        Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_790_000_000))!
    }()

    private func mail(_ from: String, _ subject: String, _ body: String, at date: Date, extra: String = "") -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        return
            "From: \(from)\r\nTo: Kabir <kabir@murena.example>\r\nCc: Raj <raj@hizen.example>\r\nSubject: \(subject)\r\nDate: \(formatter.string(from: date))\r\n\(extra)\r\n\(body)\r\n"
    }

    private func server() -> FakeMailServer {
        let mails = [
            mail("Asha <asha@acme.example>", "Login API", "Ships tonight.\r\n> old quote", at: noon),
            mail("kabir@murena.example", "Re: Login API", "Send me the key.", at: noon.addingTimeInterval(600)),
            mail("Shop <news@shop.example>", "Sale", "50% off", at: noon, extra: "List-Id: <shop>\r\n"),
        ]
        let fetch = mails.enumerated().map { index, raw in
            "* \(index + 1) FETCH (UID \(index + 1) BODY[]<0> {\(raw.utf8.count)}\r\n\(raw))\r\n"
        }.joined()
        return FakeMailServer([
            ("LIST", "* LIST (\\HasNoChildren) \"/\" INBOX\r\n* LIST () \"/\" Clients\r\nTAG OK\r\n"),
            ("UID SEARCH", "* SEARCH 1 2 3\r\nTAG OK\r\n"),
            ("UID FETCH", fetch + "TAG OK\r\n"),
        ])
    }

    @Test func anAccountIsConnectedItsMailboxesChosenAndADaysMailRead() async throws {
        let store = try scratchStore(clock: { [noon] in noon })
        let capture = try CaptureService(store: store)
        let secrets = MemorySecrets()
        let link = server()
        let source = try IMAPSource(
            store: store, capture: capture, task: HelperSpec.teamMail.task, founder: { "Kabir" }, secrets: secrets,
            open: { _, _ in link.greet() })
        try await source.connect(
            email: " Kabir@Murena.example ", host: "mail.murena.example", port: 993, username: "", password: "app-pass")
        #expect(source.available.map(\.name) == ["INBOX", "Clients"] && source.isChanging && !source.isReady)
        #expect(secrets.read("mail.kabir@murena.example") == "app-pass" && capture.policy.isEnabled(.mail))
        #expect(link.sent.withLock { $0 }.first == #"w1 LOGIN "kabir@murena.example" "app-pass""#)

        try source.choose(source.available.filter { $0.name == "INBOX" })
        #expect(source.isReady && !source.isChanging)
        #expect(source.grantLabels == ["imap:kabir@murena.example/INBOX"])
        #expect(capture.policy.allowList[.mail] == ["imap:kabir@murena.example/INBOX"])

        let reopened = try IMAPSource(
            store: store, capture: capture, task: HelperSpec.teamMail.task, founder: { "Kabir" }, secrets: secrets,
            open: { _, _ in link.greet() })
        let evidence = try await reopened.evidence(on: WorkDay(containing: noon))
        #expect(
            evidence.lines.map(\.line) == [
                "Asha — Login API: Ships tonight.", "Kabir (You) — Re: Login API: Send me the key.",
            ])
        #expect(evidence.context["members"] == ["Asha", "Raj", "Kabir (You)"])
        #expect(evidence.lines[0].id < evidence.lines[1].id)

        try reopened.signOut()
        #expect(!reopened.isReady && reopened.account == nil && secrets.read("mail.kabir@murena.example") == nil)
        #expect(capture.policy.allowList[.mail]?.isEmpty != false)
    }

    @Test func mailSwitchedOffShowsUntilMailIsTurnedOnAgain() async throws {
        let store = try scratchStore()
        try store.seedMachines(MachineTemplate.seeded.map { ($0.spec, $0.name) })
        let capture = try CaptureService(store: store)
        let crew = Crew(store: store, capture: capture, founder: { "Kabir" })
        let hizen = try #require(crew.createFolder(named: "Hizen"))
        let id = try #require(crew.create(from: .teamMail, name: "Post", in: hizen))
        let task = try #require(crew.helper(id: id)).spec.task
        try MachineKey.mailAccount(task).save(
            IMAPAccount(email: "kabir@murena.example", host: "mail.murena.example", username: "kabir@murena.example"),
            to: store)
        try MachineKey.mailboxes(task).save([Mailbox(name: "INBOX")], to: store)
        let reopened = Crew(store: store, capture: capture, founder: { "Kabir" })
        let post = try #require(reopened.helper(id: id))
        #expect(post.isReady)

        await post.read()
        #expect(post.problem?.hasPrefix("Could not read the day") == true)
        let settings = CaptureSettings(service: capture)
        #expect(settings.switchedOff(.mail)?.name == "Mail")
        settings.set(.mail, on: true)
        #expect(settings.switchedOff(.mail) == nil)
        for _ in 0..<20 where post.problem != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(post.problem == nil, "turning Mail on clears the switched-off message")
        #expect(settings.switchedOff(.screen) == nil, "Screen has its own notice")
    }

    @Test func theMailMachineIsAddableAndReadsThroughIMAP() throws {
        let store = try scratchStore()
        try store.seedMachines(MachineTemplate.seeded.map { ($0.spec, $0.name) })
        let crew = Crew(store: store, capture: try CaptureService(store: store), founder: { "Kabir" })
        let hizen = try #require(crew.createFolder(named: "Hizen"))
        let id = try #require(crew.create(from: .teamMail, name: "Post", in: hizen))
        let post = try #require(crew.helper(id: id))
        #expect(post.source is IMAPSource && post.isChoosingSource)
        #expect(crew.factKeepers.contains { $0 === post })
    }
}
