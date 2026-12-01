import CaptureService
import Foundation
import MailReader
import Observation
import WorkbenchCore

@Observable
final class IMAPSource: MachineSource {
    static let lineLimit = 2_000

    private(set) var account: IMAPAccount?
    private(set) var mailboxes: [Mailbox] = []
    private(set) var available: [Mailbox] = []
    private(set) var isChanging = false

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let capture: CaptureService
    @ObservationIgnored private let task: String
    @ObservationIgnored private let founder: () -> String
    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let open: IMAPOpener
    @ObservationIgnored private var password: String?

    init(
        store: Store, capture: CaptureService, task: String, founder: @escaping () -> String,
        secrets: SecretStore = KeychainSecrets(), open: @escaping IMAPOpener = TLSLink.open
    ) throws {
        self.store = store
        self.capture = capture
        self.task = task
        self.founder = founder
        self.secrets = secrets
        self.open = open
        account = try MachineKey.mailAccount(task).load(from: store)
        mailboxes = try MachineKey.mailboxes(task).load(from: store) ?? []
    }

    let scope = ""
    var isReady: Bool { account != nil && !mailboxes.isEmpty }
    var grantLabels: [String?] { account.map { account in mailboxes.map { Self.label($0, of: account) } } ?? [] }

    static func label(_ mailbox: Mailbox, of account: IMAPAccount) -> String { "imap:\(account.email)/\(mailbox.name)" }

    static func secretName(_ account: IMAPAccount) -> String { "mail.\(account.email)" }

    func connect(email: String, host: String, port: Int, username: String, password: String) async throws {
        let address = email.trimmingCharacters(in: .whitespaces).lowercased()
        let user = username.trimmingCharacters(in: .whitespaces)
        let account = IMAPAccount(
            email: address, host: host.trimmingCharacters(in: .whitespaces).lowercased(), port: port,
            username: user.isEmpty ? address : user)
        guard address.contains("@"), !account.host.isEmpty, !password.isEmpty else {
            throw IMAPError.unreachable("fill in the address, the IMAP server and the app password")
        }
        if !capture.policy.isEnabled(.mail) { try capture.update { $0.switches[.mail] = true } }
        let found = try await IMAPReader(account: account, password: password, open: open)
            .mailboxes(policy: capture.policy)
        try secrets.save(password, as: Self.secretName(account))
        try MachineKey.mailAccount(task).save(account, to: store)
        self.password = password
        self.account = account
        available = found
        isChanging = true
    }

    func change() async throws {
        guard let account else { return }
        available = try await IMAPReader(account: account, password: try savedPassword(), open: open)
            .mailboxes(policy: capture.policy)
        isChanging = true
    }

    func choose(_ chosen: [Mailbox]) throws {
        guard let account, !chosen.isEmpty else { return }
        let old = Set(mailboxes.map { Self.label($0, of: account) })
        try capture.update {
            $0.switches[.mail] = true
            $0.allowList[.mail, default: []].subtract(old)
            $0.allowList[.mail, default: []].formUnion(chosen.map { Self.label($0, of: account) })
        }
        try MachineKey.mailboxes(task).save(chosen, to: store)
        mailboxes = chosen
        keep()
    }

    func keep() {
        isChanging = false
        available = []
    }

    func signOut() throws {
        if let account {
            let labels = Set(mailboxes.map { Self.label($0, of: account) })
            try capture.update { $0.allowList[.mail, default: []].subtract(labels) }
            try secrets.remove(Self.secretName(account))
        }
        try MachineKey.mailAccount(task).clear(in: store)
        try MachineKey.mailboxes(task).clear(in: store)
        account = nil
        mailboxes = []
        password = nil
        keep()
    }

    func evidence(on day: WorkDay) async throws -> EvidenceSet {
        guard let account, !mailboxes.isEmpty else { return EvidenceSet(lines: []) }
        let emails = try await IMAPReader(account: account, password: try savedPassword(), open: open)
            .emails(in: mailboxes.map(\.name), from: day.start, to: day.end, policy: capture.policy)
        let me = founderLabel(founder())
        let order = Dictionary(mailboxes.enumerated().map { ($1.name, Int64($0)) }, uniquingKeysWith: { a, _ in a })
        var people: [String] = []
        let lines = emails.map { read -> Evidence in
            let mail = read.email
            let sender = mail.from?.address == account.email ? me : mail.from?.label ?? "Someone"
            for person in ([mail.from].compactMap { $0 } + mail.to + mail.cc) where person.address != account.email {
                if !people.contains(person.label) { people.append(person.label) }
            }
            let body = String(mail.text.replacingOccurrences(of: "\n", with: " ").prefix(Self.lineLimit))
            let subject = mail.subject.isEmpty ? "(no subject)" : mail.subject
            let id = Int64(read.sentAt.timeIntervalSince1970 * 1000) * 100 + (order[read.mailbox] ?? 0)
            return Evidence(
                id: id, start: read.sentAt, line: "\(sender) — \(subject): \(body)",
                quotable: [body, subject].filter { !$0.isEmpty })
        }
        return EvidenceSet(lines: lines, context: ["members": people + [me], "founder": [me]])
    }

    private func savedPassword() throws -> String {
        if let password { return password }
        guard let account, let saved = secrets.read(Self.secretName(account)) else {
            throw IMAPError.loginFailed("no app password is saved; connect the account again")
        }
        password = saved
        return saved
    }
}
