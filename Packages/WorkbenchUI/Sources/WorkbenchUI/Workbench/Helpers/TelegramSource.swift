import CaptureService
import Foundation
import LocalSources
import Observation
import TelegramReader
import WorkbenchCore

struct TelegramConsent: Codable, Equatable {
    var chat: Int64
    var people: [TelegramMember]
    var at: Date
}

@Observable
final class TelegramSource: MachineSource {
    private(set) var consents: [TelegramConsent] = []
    private(set) var chats: [TelegramChat] = []
    private(set) var available: [TelegramChat] = []
    private(set) var asking: TelegramChat?
    private(set) var askingPeople: [TelegramMember] = []
    private(set) var members: [TelegramMember] = []
    private(set) var paused: [Int64: [TelegramMember]] = [:]
    private(set) var isChanging = false
    let account: TelegramAccount

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let capture: CaptureService
    @ObservationIgnored private let founder: () -> String
    @ObservationIgnored private let othersReading: () -> Set<String>
    @ObservationIgnored private let chatsKey: StateKey<[TelegramChat]>
    @ObservationIgnored private let consentsKey: StateKey<[TelegramConsent]>
    @ObservationIgnored private let hear: VoiceHearing

    init(
        store: Store, capture: CaptureService, account: TelegramAccount, task: String,
        founder: @escaping () -> String, othersReading: @escaping () -> Set<String> = { [] },
        hear: @escaping VoiceHearing = VoiceText.texts(in:)
    ) throws {
        self.store = store
        self.hear = hear
        self.capture = capture
        self.account = account
        self.founder = founder
        self.othersReading = othersReading
        chatsKey = MachineKey.telegramChats(task)
        consentsKey = MachineKey.telegramConsents(task)
        if let saved = try chatsKey.load(from: store) {
            chats = saved
            consents = try consentsKey.load(from: store) ?? []
        } else if let chat = try MachineKey.telegramChat(task).load(from: store) {
            chats = [chat]
            consents = try MachineKey.telegramConsent(task).load(from: store).map { [$0] } ?? []
        }
        consents = consents.filter { consent in chats.contains { $0.id == consent.chat } }
        chats = chats.filter { chat in consents.contains { $0.chat == chat.id } }
        members = Self.people(in: consents)
    }

    var chat: TelegramChat? { chats.count == 1 ? chats.first : nil }
    var isSeveral: Bool { chats.count > 1 }
    var scope: String { chat?.label ?? "" }
    var isReady: Bool { !chats.isEmpty }
    var context: [String: [String]] { ["members": members.map(\.name)] }
    var grantLabels: [String?] { isSeveral ? chats.map(\.label) : [scope.isEmpty ? nil : scope] }

    func consent(of chat: TelegramChat) -> TelegramConsent? { consents.first { $0.chat == chat.id } }

    func loadChats() async throws {
        try await account.waitUntilReady()
        available = try await account.service.chats()
    }

    func ask(_ chat: TelegramChat) async throws {
        try await account.waitUntilReady()
        askingPeople = try await account.service.members(of: chat.id)
        asking = chat
    }

    func confirmEveryoneAgreed() throws {
        guard let chat = asking else { return }
        let agreed = TelegramConsent(chat: chat.id, people: askingPeople, at: store.clock())
        try capture.update {
            $0.switches[.telegram] = true
            $0.allowList[.telegram, default: []].insert(chat.label)
        }
        if !chats.contains(where: { $0.id == chat.id }) { chats.append(chat) }
        consents.removeAll { $0.chat == chat.id }
        consents.append(agreed)
        paused[chat.id] = nil
        try save()
        isChanging = true
        backToChats()
    }

    func askAgain(_ chat: TelegramChat) async throws {
        isChanging = true
        try await ask(chat)
    }

    func remove(_ chat: TelegramChat) throws {
        if !othersReading().contains(chat.label) {
            try capture.update { $0.allowList[.telegram, default: []].remove(chat.label) }
        }
        chats.removeAll { $0.id == chat.id }
        consents.removeAll { $0.chat == chat.id }
        paused[chat.id] = nil
        try save()
    }

    func stopReading() throws {
        for chat in chats { try remove(chat) }
        keep()
    }

    func change() { isChanging = true }

    func keep() {
        isChanging = false
        available = []
        backToChats()
    }

    func backToChats() {
        asking = nil
        askingPeople = []
    }

    private func save() throws {
        try chatsKey.save(chats, to: store)
        try consentsKey.save(consents, to: store)
        members = Self.people(in: consents)
    }

    private static func people(in consents: [TelegramConsent]) -> [TelegramMember] {
        var seen: Set<Int64> = []
        return consents.flatMap(\.people).filter { seen.insert($0.id).inserted }
    }

    func evidence(on day: WorkDay) async throws -> EvidenceSet {
        guard !consents.isEmpty else { return EvidenceSet(lines: []) }
        try await account.waitUntilReady()
        var messages: [(chat: TelegramChat, message: TelegramMessage)] = []
        var people: [TelegramMember] = []
        var stopped: [Int64: [TelegramMember]] = [:]
        for chat in chats {
            guard let consent = consent(of: chat) else { continue }
            let reader = TelegramChatReader(
                service: account.service, chat: chat.id, agreed: Set(consent.people.map(\.id)), policy: store,
                me: founderLabel(founder()))
            do {
                let read = try await reader.read(from: day.start, to: day.end)
                messages += read.messages.map { (chat, $0) }
                people += read.members
            } catch let missing as TelegramConsentMissing {
                stopped[chat.id] = missing.people
            }
        }
        paused = stopped
        if messages.isEmpty, let missing = stopped.values.first { throw TelegramConsentMissing(people: missing) }
        var seen: Set<Int64> = []
        members = people.filter { seen.insert($0.id).inserted }
        let voices = await hear(messages.compactMap(\.message.voice))
        let lines = messages.sorted { ($0.message.date, $0.message.id) < ($1.message.date, $1.message.id) }
            .compactMap { chat, message in
                line(message, id: isSeveral ? Self.orderedID(message, in: chat) : message.id, voices: voices).map {
                    line in
                    guard isSeveral else { return line }
                    var named = line
                    named.line = "[\(chat.title)] " + line.line
                    return named
                }
            }
        return EvidenceSet(
            lines: lines,
            context: ["members": members.map(\.name) + [founderLabel(founder())], "founder": [founderLabel(founder())]])
    }

    static func orderedID(_ message: TelegramMessage, in chat: TelegramChat) -> Int64 {
        Int64(message.date.timeIntervalSince1970 * 1000) * 1000 + abs(chat.id % 1000)
    }

    private func line(_ message: TelegramMessage, id: Int64, voices: [URL: String]) -> Evidence? {
        let heard = message.voice.flatMap { voices[$0] }.flatMap { $0.isEmpty ? nil : "\(VoiceText.tag) \($0)" }
        let text = [heard, message.title, message.text].compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: " — ")
        guard !text.isEmpty else { return nil }
        let sender = message.isOutgoing ? founderLabel(founder()) : message.sender
        return Evidence(id: id, start: message.date, line: "\(sender): \(text)", quotable: [text])
    }
}
