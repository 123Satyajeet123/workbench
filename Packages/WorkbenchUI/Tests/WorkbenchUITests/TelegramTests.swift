import CaptureService
import Foundation
import LocalSources
import Synchronization
import TelegramReader
import Testing
import WorkbenchCore

@testable import WorkbenchUI

private final class FakeTelegram: TelegramService, Sendable {
    let people = Mutex<[TelegramMember]>([])
    let peopleByChat = Mutex<[Int64: [TelegramMember]]>([:])
    let history = Mutex<[TelegramMessage]>([])
    let connected = Mutex<[TelegramKeys]>([])
    let tags = Mutex<[String]>([])
    let disconnects = Mutex(0)
    let report = Mutex<(@Sendable (TelegramLogin) -> Void)?>(nil)

    func connect(_ keys: TelegramKeys, policy: CapturePolicy, onChange: @escaping @Sendable (TelegramLogin) -> Void)
        throws
    {
        try TelegramGate.check(policy)
        connected.withLock { $0.append(keys) }
        report.withLock { $0 = onChange }
        onChange(.ready(name: "Kabir"))
    }
    func disconnect() {
        disconnects.withLock { $0 += 1 }
        report.withLock { $0 }?(.paused)
    }
    func checkPassword(_ password: String) async throws {}
    func chats() async throws -> [TelegramChat] { [team, family, ravi] }
    func members(of chat: Int64) async throws -> [TelegramMember] {
        peopleByChat.withLock { $0[chat] } ?? people.withLock { $0 }
    }
    func messages(in chat: Int64, from start: Date, to end: Date, me: String) async throws -> [TelegramMessage] {
        tags.withLock { $0.append(me) }
        return history.withLock { $0 }
    }
    func signOut() async throws {}
}

nonisolated private let team = TelegramChat(id: -100_111, title: "Acme team", memberCount: 3)
nonisolated private let family = TelegramChat(id: -100_222, title: "Family", memberCount: 5)
nonisolated private let ravi = TelegramChat(id: 777, title: "Ravi", memberCount: 2, isGroup: false)
nonisolated private let asha = TelegramMember(id: 1, name: "Asha")
nonisolated private let bharat = TelegramMember(id: 2, name: "Bharat")
nonisolated private let apiHash = "0123456789abcdef0123456789abcdef"

@Suite struct TelegramTests {
    private let noon: Date = {
        Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_790_000_000))!
    }()

    private func makeRelay(reply: String = #"{"items":[]}"#, hear: @escaping VoiceHearing = { _ in [:] }) throws -> (
        HelperModel, Store, CaptureService, ScriptedModel, TelegramSource, FakeTelegram
    ) {
        let now = noon
        let store = try scratchStore(clock: { now })
        let capture = try CaptureService(store: store)
        let service = FakeTelegram()
        service.people.withLock { $0 = [asha, bharat] }
        let account = TelegramAccount(service: service, capture: capture, secrets: MemorySecrets())
        let source = try TelegramSource(
            store: store, capture: capture, account: account, task: HelperSpec.teamTelegram.task,
            founder: { "Kabir" }, hear: hear)
        let model = ScriptedModel(reply)
        let relay = HelperModel(
            machine: .test(.teamTelegram, "Relay"), source: source, store: store,
            makeModel: { _ in RecordedModel(model, store: store) })
        return (relay, store, capture, model, source, service)
    }

    private func connected(_ source: TelegramSource) async throws {
        try source.account.connect(apiID: "12345", apiHash: apiHash)
        for _ in 0..<50 where !source.account.isReady { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func aVoiceNoteIsReadAsWhatWasSaidAndOneNotHeardIsLeftOut() async throws {
        let note = URL(fileURLWithPath: "/notes/heard.oga")
        let (_, _, _, _, source, service) = try makeRelay(hear: { urls in
            Dictionary(uniqueKeysWithValues: urls.filter { $0 == note }.map { ($0, "the API keys are in") })
        })
        try await connected(source)
        try await source.ask(team)
        try source.confirmEveryoneAgreed()
        service.history.withLock {
            $0 = [
                TelegramMessage(
                    id: 1, chat: team.id, date: noon, kind: .voiceNote, sender: "Asha", isOutgoing: false, text: "",
                    voice: note),
                TelegramMessage(
                    id: 2, chat: team.id, date: noon, kind: .voiceNote, sender: "Bharat", isOutgoing: false, text: "",
                    voice: URL(fileURLWithPath: "/notes/silent.oga")),
            ]
        }
        let lines = try await source.evidence(on: WorkDay(containing: noon)).lines
        #expect(lines.map(\.line) == ["Asha: [voice note] the API keys are in"])
        #expect(lines.first?.quotable == ["[voice note] the API keys are in"])
    }

    @Test func aNewMachineReadsWhatsAppOrTelegram() {
        #expect(MachineTemplate.addable == [.team, .teamTelegram])
        #expect(MachineTemplate.addable.map(\.reads) == ["WhatsApp", "Telegram"])
    }

    @Test func switchingTelegramOrCaptureOffClosesTheConnectionAndConnectingAgainResumes() async throws {
        let (_, _, capture, _, source, service) = try makeRelay()
        try await connected(source)
        try capture.update { $0.switches[.telegram] = false }
        for _ in 0..<50 where source.account.login != .paused { try await Task.sleep(for: .milliseconds(10)) }
        #expect(service.disconnects.withLock { $0 } == 1 && source.account.login == .paused)
        await #expect(throws: TelegramFailure.self) { try await source.account.waitUntilReady(polls: 1) }

        try source.account.resume()
        for _ in 0..<50 where !source.account.isReady { try await Task.sleep(for: .milliseconds(10)) }
        #expect(source.account.isReady && capture.policy.isEnabled(.telegram))
        try capture.update { $0.mode = .off }
        for _ in 0..<50 where source.account.login != .paused { try await Task.sleep(for: .milliseconds(10)) }
        #expect(service.disconnects.withLock { $0 } == 2)
    }

    @Test func keysThatAreNotAnIDAndAHashAreRefusedAndGoodOnesSwitchTelegramOn() async throws {
        let (_, _, capture, _, source, service) = try makeRelay()
        #expect(throws: TelegramFailure.self) { try source.account.connect(apiID: "abc", apiHash: apiHash) }
        #expect(throws: TelegramFailure.self) { try source.account.connect(apiID: "12345", apiHash: "short") }
        #expect(service.connected.withLock { $0.isEmpty } && !capture.policy.isEnabled(.telegram))
        try await connected(source)
        #expect(source.account.isReady && capture.policy.isEnabled(.telegram))
        let keys = try #require(service.connected.withLock { $0.first })
        #expect(keys.apiID == 12345 && keys.apiHash == apiHash && keys.databaseKey.count == 32)
    }

    @Test func aGroupIsReadOnlyAfterYouConfirmEveryoneInItAgreed() async throws {
        let (relay, store, capture, _, source, _) = try makeRelay()
        try await connected(source)
        try await source.loadChats()
        try await source.ask(team)
        #expect(source.askingPeople == [asha, bharat])
        #expect(!relay.isReady && capture.policy.allowList[.telegram, default: []].isEmpty)

        try source.confirmEveryoneAgreed()
        #expect(relay.isReady && source.asking == nil && relay.isChoosingSource, "you can add more chats")
        source.keep()
        #expect(!relay.isChoosingSource)
        #expect(capture.policy.allowList[.telegram] == [team.label])
        #expect(capture.policy.authorize(CaptureRequest(kind: .telegram, label: family.label), at: noon).grant == nil)
        let reopened = try TelegramSource(
            store: store, capture: capture, account: source.account, task: HelperSpec.teamTelegram.task,
            founder: { "Kabir" })
        #expect(reopened.chat == team && reopened.consent(of: team)?.people == [asha, bharat] && reopened.isReady)
    }

    @Test func readingADaySendsTheGroupsLinesAndKeepsTheFacts() async throws {
        let reply = #"""
            {"items":[{"person":"Asha","project":"Login","kind":"done","text":"Login API","eta":"","asks":"fyi","stance":"said","cite":11,"quote":"login API done"}],"closes":[]}
            """#
        let (relay, _, _, model, source, service) = try makeRelay(reply: reply)
        try await connected(source)
        try await source.ask(team)
        try source.confirmEveryoneAgreed()
        service.history.withLock {
            $0 = [
                TelegramMessage(
                    id: 10, chat: team.id, date: noon.addingTimeInterval(-60), kind: .text, sender: "Kabir",
                    isOutgoing: true, text: "ki aaj kya kiya?"),
                TelegramMessage(
                    id: 11, chat: team.id, date: noon, kind: .text, sender: "Asha", isOutgoing: false,
                    text: "login API done"),
                TelegramMessage(
                    id: 12, chat: team.id, date: noon, kind: .document, sender: "Bharat", isOutgoing: false, text: "",
                    title: "spec.pdf"),
            ]
        }
        await relay.read()

        let input = try #require(model.inputs.withLock { $0.first })
        #expect(input.contains("Kabir (You): ki aaj kya kiya?"))
        #expect(input.contains("Founder: Kabir (You)"))
        #expect(input.contains("Asha: login API done") && input.contains("Bharat: spec.pdf"))
        #expect(relay.items.map(\.quote) == ["login API done"])
        #expect(relay.items.map(\.source) == [.telegram])
        #expect(service.tags.withLock { $0 } == ["Kabir (You)"])
    }

    @Test func someoneNewInTheGroupStopsTheReadUntilYouAskAgain() async throws {
        let (relay, _, _, model, source, service) = try makeRelay()
        try await connected(source)
        try await source.ask(team)
        try source.confirmEveryoneAgreed()
        let chitra = TelegramMember(id: 3, name: "Chitra")
        service.people.withLock { $0.append(chitra) }
        await relay.read()
        #expect(model.inputs.withLock { $0.isEmpty })
        #expect(relay.problem?.contains("Chitra") == true)

        #expect(source.paused[team.id] == [chitra])
        try await source.askAgain(team)
        #expect(relay.isChoosingSource && source.askingPeople.contains(chitra))
        try source.confirmEveryoneAgreed()
        #expect(source.consent(of: team)?.people.contains(chitra) == true && source.paused.isEmpty)
        source.keep()
        #expect(!relay.isChoosingSource)
    }

    @Test func stoppingForgetsTheGroupAndTakesBackItsPermission() async throws {
        let (relay, store, capture, _, source, _) = try makeRelay()
        try await connected(source)
        try await source.ask(team)
        try source.confirmEveryoneAgreed()
        try source.stopReading()
        #expect(!relay.isReady && capture.policy.allowList[.telegram, default: []].isEmpty)
        let reopened = try TelegramSource(
            store: store, capture: capture, account: source.account, task: HelperSpec.teamTelegram.task,
            founder: { "Kabir" })
        #expect(reopened.chats.isEmpty && reopened.consents.isEmpty)
    }

    @Test func severalChatsAreReadTogetherTaggedByNameAndANewcomerPausesOnlyTheirGroup() async throws {
        let (relay, _, capture, model, source, service) = try makeRelay()
        try await connected(source)
        try await source.loadChats()
        #expect(source.available.map(\.isGroup) == [true, true, false], "groups and direct chats")
        try await source.ask(team)
        try source.confirmEveryoneAgreed()
        source.change()
        service.peopleByChat.withLock { $0[ravi.id] = [TelegramMember(id: 9, name: "Ravi")] }
        try await source.ask(ravi)
        try source.confirmEveryoneAgreed()
        source.keep()
        #expect(source.chats == [team, ravi] && capture.policy.allowList[.telegram] == [team.label, ravi.label])
        service.history.withLock {
            $0 = [
                TelegramMessage(
                    id: 1, chat: team.id, date: noon, kind: .text, sender: "Asha", isOutgoing: false, text: "API done"),
                TelegramMessage(
                    id: 2, chat: ravi.id, date: noon, kind: .text, sender: "Ravi", isOutgoing: false, text: "call at 5?"
                ),
            ]
        }
        await relay.read()
        let input = try #require(model.inputs.withLock { $0.last })
        #expect(input.contains("[Acme team] Asha: API done") && input.contains("[Ravi] Ravi: call at 5?"))

        service.people.withLock { $0.append(TelegramMember(id: 3, name: "Chitra")) }
        let lines = try await source.evidence(on: WorkDay(containing: noon)).lines
        #expect(lines.map(\.line) == ["[Ravi] Ravi: call at 5?"], "the group pauses; the direct chat is still read")
        #expect(source.paused[team.id]?.map(\.name) == ["Chitra"])
    }

    @Test func aLaterMessageInAChatWithSmallerNumbersIsStillNew() async throws {
        let (relay, _, _, model, source, service) = try makeRelay(reply: #"{"items":[],"closes":[]}"#)
        try await connected(source)
        service.peopleByChat.withLock { $0[ravi.id] = [TelegramMember(id: 9, name: "Ravi")] }
        for chat in [team, ravi] {
            source.change()
            try await source.ask(chat)
            try source.confirmEveryoneAgreed()
        }
        source.keep()
        func say(_ id: Int64, in chat: TelegramChat, _ text: String, at minutes: Double) -> TelegramMessage {
            TelegramMessage(
                id: id, chat: chat.id, date: noon.addingTimeInterval(minutes * 60), kind: .text, sender: chat.title,
                isOutgoing: false, text: text)
        }
        service.history.withLock { $0 = [say(5_000, in: team, "standup at 10", at: 0), say(2, in: ravi, "hi", at: 1)] }
        await relay.read()
        service.history.withLock { $0.append(say(3, in: ravi, "can we move to 6?", at: 30)) }
        await relay.read()
        #expect(model.inputs.withLock { $0.count } == 2)
        #expect(
            model.inputs.withLock {
                $0.last?.contains("New since the last reading") == true
                    && $0.last?.contains("can we move to 6?") == true
            })
    }

    @Test func launchingReadsNoSecretAndTheOldThreeBecomeOneKeepingTheDatabaseKey() throws {
        let store = try scratchStore()
        let capture = try CaptureService(store: store)
        let secrets = MemorySecrets()
        let databaseKey = Data(repeating: 7, count: 32).base64EncodedString()
        try secrets.save("12345", as: "telegram.apiID")
        try secrets.save(apiHash, as: "telegram.apiHash")
        try secrets.save(databaseKey, as: "telegram.databaseKey")
        let service = FakeTelegram()
        let account = TelegramAccount(service: service, capture: capture, secrets: secrets)
        #expect(account.hasKeys && secrets.reads.withLock { $0 }.isEmpty, "a launch asks the Keychain for nothing")

        try account.resume()
        #expect(service.connected.withLock { $0.first?.databaseKey } == Data(repeating: 7, count: 32))
        #expect(secrets.values.withLock { Set($0.keys) } == [TelegramAccount.Name.keys], "one entry, so one prompt")

        try account.forgetKeys()
        #expect(!account.hasKeys && secrets.values.withLock { $0["telegram.databaseKey"] } == databaseKey)
        try account.connect(apiID: "777", apiHash: apiHash)
        #expect(service.connected.withLock { $0.last?.databaseKey } == Data(repeating: 7, count: 32))
        #expect(secrets.values.withLock { Set($0.keys) } == [TelegramAccount.Name.keys])
    }

    @Test func aMachineThatReadOneGroupKeepsIt() async throws {
        let (_, store, capture, _, source, _) = try makeRelay()
        let task = HelperSpec.teamTelegram.task
        try MachineKey.telegramChat(task).save(team, to: store)
        try MachineKey.telegramConsent(task).save(TelegramConsent(chat: team.id, people: [asha], at: noon), to: store)
        let reopened = try TelegramSource(
            store: store, capture: capture, account: source.account, task: task, founder: { "Kabir" })
        #expect(reopened.chats == [team] && reopened.consent(of: team)?.people == [asha] && reopened.isReady)
    }
}
