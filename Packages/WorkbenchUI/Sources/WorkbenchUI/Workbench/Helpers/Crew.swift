import CaptureService
import Foundation
import LocalSources
import Observation
import TelegramReader
import WorkbenchCore

@Observable
final class Crew {
    private(set) var machines: [HelperModel] = []
    private(set) var folders: [Folder] = []
    private(set) var folderIDs: [String: String] = [:]
    let problems = ProblemSlot()
    var problem: String? { problems.text }

    @ObservationIgnored private var itemListeners: [() -> Void] = []
    @ObservationIgnored private let store: Store
    @ObservationIgnored private let capture: CaptureService
    @ObservationIgnored private let founder: () -> String
    @ObservationIgnored private let makeModel: ((ModelChoice) -> RecordedModel)?
    @ObservationIgnored private let alarm: VersionAlarm
    @ObservationIgnored private let telegramService: (String) -> any TelegramService
    @ObservationIgnored private var folderTelegram: [String: TelegramAccount] = [:]
    @ObservationIgnored private var sourceKeys: [Int64: String] = [:]
    let notifications: Notifications
    let telegram: TelegramAccount

    convenience init(
        store: Store, capture: CaptureService, founder: @escaping () -> String,
        makeModel: ((ModelChoice) -> RecordedModel)? = nil, notifier: Notifier = SystemNotifier(),
        telegram: TelegramAccount? = nil
    ) {
        self.init(
            store: store, capture: capture, founder: founder, makeModel: makeModel,
            notifications: Notifications(notifier: notifier), telegram: telegram)
    }

    init(
        store: Store, capture: CaptureService, founder: @escaping () -> String,
        makeModel: ((ModelChoice) -> RecordedModel)?, notifications: Notifications, telegram: TelegramAccount? = nil,
        telegramService: ((String) -> any TelegramService)? = nil
    ) {
        self.store = store
        self.telegramService =
            telegramService ?? { TDLibTelegram(folder: store.directory.appending(path: "Telegram-\($0)")) }
        self.capture = capture
        self.founder = founder
        self.makeModel = makeModel
        self.notifications = notifications
        self.telegram =
            telegram
            ?? TelegramAccount(
                service: TDLibTelegram(folder: AppLaunch.defaultStoreFolder.appending(path: "Telegram")),
                capture: capture)
        alarm = VersionAlarm(store: store, notifications: notifications, problems: problems)
        reload()
        followCapture()
    }

    private func followCapture() {
        withObservationTracking {
            _ = capture.policy
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.clearSwitchedOff()
                self?.followCapture()
            }
        }
    }

    func clearSwitchedOff() {
        let switchedOff = ReadError.denied(.sourceSwitchedOff).localizedDescription
        for helper in machines
        where capture.policy.isEnabled(helper.spec.source.kind) && helper.problem?.hasSuffix(switchedOff) == true {
            helper.problems.dismiss()
        }
    }

    func onItemsChanged(_ listener: @escaping () -> Void) { itemListeners.append(listener) }

    var timeline: HelperModel? { machines.first { $0.spec.task == HelperSpec.timeline.task } }

    var team: HelperModel? { machines.first { $0.machine.template == HelperSpec.team.task } }

    var factKeepers: [HelperModel] {
        MachineTemplate.addable.flatMap { template in machines.filter { $0.machine.template == template.spec.task } }
    }

    var sentinel: HelperModel? { machines.first { $0.machine.template == HelperSpec.derailment.task } }

    var crew: [HelperModel] { machines.filter { $0 !== timeline } }

    var followable: HelperModel? { machines.first { $0.spec.lifecycle != nil } }

    static let nothingToFollow =
        "Add Pip first. This machine follows its open plans, blockers, commitments, questions and decisions."

    func helper(id: Int64) -> HelperModel? { machines.first { $0.machine.id == id } }

    func helper(task: String) -> HelperModel? { machines.first { $0.spec.task == Trial.machineTask(of: task) } }

    func name(ofTask task: String) -> String {
        guard let name = helper(task: task)?.name else {
            return task
        }
        return Trial.isTrial(task) ? "\(name) · new brief" : name
    }

    func switchToTrial(_ helper: HelperModel) {
        guard let trial = helper.trial else { return }
        let parent = HelperModel.Version(helper.spec)
        revise(helper, to: trial.version)
        problems.attempt("log the switch") {
            try store.log(
                Decision(
                    at: store.clock(), task: helper.spec.task, kind: .promote, by: .person, brief: trial.version.brief,
                    parentBrief: parent.brief,
                    detail: HelperImprovement.counts(trial.result).merging(trial.version.detail(parent: parent)) {
                        a, _ in a
                    }
                )
            )
        }
        helper.endTrial()
    }

    func reload() {
        problems.attempt("read the machines") {
            let records = try store.queries.machines()
            folders = try FolderKey.all.load(from: store) ?? []
            let known = Set(folders.map(\.id))
            folderIDs = Dictionary(
                uniqueKeysWithValues: try records.compactMap { record in
                    try MachineKey.folder(record.task).load(from: store).flatMap {
                        known.contains($0) ? (record.task, $0) : nil
                    }
                })
            machines = try records.map { record in
                let folder = folderIDs[record.task].flatMap { id in folders.first { $0.id == id } }
                let key = Self.sourceKey(record, in: folder)
                if let model = helper(id: record.id), sourceKeys[record.id] == key {
                    model.update(record)
                    return model
                }
                helper(id: record.id)?.schedule.stop()
                let model = HelperModel(
                    machine: record, source: try source(for: record, in: folder), store: store,
                    makeModel: makeModel, notifications: notifications)
                model.itemsChanged = { [weak self, weak model] in
                    for listener in self?.itemListeners ?? [] { listener() }
                    if let model { self?.alarm.check(model, revert: { self?.revise($0, to: $1) }) }
                }
                model.schedule.start()
                sourceKeys[record.id] = key
                return model
            }
            for helper in machines { helper.isPausedByFolder = folder(of: helper)?.isPaused ?? false }
        }
    }

    private static func sourceKey(_ machine: Machine, in folder: Folder?) -> String {
        switch machine.spec.source {
        case .telegramChat: folder?.ownsTelegram == true ? "telegram:\(folder?.id ?? "")" : "telegram"
        case .whatsappChat: folder?.readsWhatsAppBusiness == true ? "whatsapp:business" : "whatsapp"
        default: ""
        }
    }

    func telegram(for folder: Folder?) -> TelegramAccount {
        guard let folder, folder.ownsTelegram else { return telegram }
        if let account = folderTelegram[folder.id] { return account }
        let account = TelegramAccount(
            service: telegramService(folder.id), capture: capture, keyring: telegram.keyring, owner: folder.id)
        folderTelegram[folder.id] = account
        return account
    }

    func setOwnsTelegram(_ folder: Folder, _ owns: Bool) {
        if !owns { folderTelegram.removeValue(forKey: folder.id)?.service.disconnect() }
        change(folder, doing: "change \(folder.name)'s Telegram login") { $0.ownsTelegram = owns }
    }

    func setGitLab(_ folder: Folder, host: String?, user: String?) {
        change(folder, doing: "change \(folder.name)'s GitLab") {
            $0.gitlabHost = host
            $0.gitlabUser = user
        }
    }

    func setReadsWhatsAppBusiness(_ folder: Folder, _ business: Bool) {
        change(folder, doing: "change \(folder.name)'s WhatsApp") { $0.readsWhatsAppBusiness = business }
    }

    func folder(of helper: HelperModel) -> Folder? {
        folderIDs[helper.spec.task].flatMap { id in folders.first { $0.id == id } }
    }

    func machines(in folder: Folder?) -> [HelperModel] { crew.filter { self.folder(of: $0)?.id == folder?.id } }

    @discardableResult
    func createFolder(named name: String) -> Folder? {
        guard let name = name.cleaned else { return nil }
        let folder = Folder(id: UUID().uuidString, name: name)
        save(folders + [folder], doing: "add the folder")
        return folders.contains(folder) ? folder : nil
    }

    func rename(_ folder: Folder, to name: String) {
        guard let name = name.cleaned else { return }
        change(folder, doing: "rename \(folder.name)") { $0.name = name }
    }

    func setPaused(_ folder: Folder, _ paused: Bool) {
        change(folder, doing: "pause \(folder.name)") { $0.isPaused = paused }
    }

    private func change(_ folder: Folder, doing work: String, _ edit: (inout Folder) -> Void) {
        save(
            folders.map { old in
                guard old.id == folder.id else { return old }
                var new = old
                edit(&new)
                return new
            }, doing: work)
    }

    func delete(_ folder: Folder) {
        folderTelegram.removeValue(forKey: folder.id)?.service.disconnect()
        problems.attempt("delete \(folder.name)") {
            for helper in machines(in: folder) { try MachineKey.folder(helper.spec.task).clear(in: store) }
            try FolderKey.all.save(folders.filter { $0.id != folder.id }, to: store)
        }
        reload()
    }

    func move(_ helper: HelperModel, to folder: Folder?) {
        problems.attempt("move \(helper.name)") {
            if let folder {
                try MachineKey.folder(helper.spec.task).save(folder.id, to: store)
            } else {
                try MachineKey.folder(helper.spec.task).clear(in: store)
            }
        }
        reload()
    }

    func togglePause(_ helper: HelperModel) {
        if helper.isPausedByFolder, let folder = folder(of: helper) {
            setPaused(folder, false)
        } else {
            setPaused(helper, !helper.isPaused)
        }
    }

    private func save(_ folders: [Folder], doing work: String) {
        problems.attempt(work) { try FolderKey.all.save(folders, to: store) }
        reload()
    }

    @discardableResult
    func create(from template: MachineTemplate, name: String) -> Int64? {
        create(spec: template.spec, template: template.spec.task, name: name.cleaned ?? template.name)
    }

    @discardableResult
    func create(from template: MachineTemplate, name: String, in folder: Folder) -> Int64? {
        guard let id = create(from: template, name: name), let helper = helper(id: id) else { return nil }
        move(helper, to: folder)
        return id
    }

    @discardableResult
    func create(spec: HelperSpec, template: String, name: String) -> Int64? {
        var spec = spec
        if spec.needsFollowed {
            guard let followed = followable else {
                problems.show(Self.nothingToFollow)
                return nil
            }
            spec.follows = followed.spec.task
        }
        var id: Int64?
        problems.attempt("add the machine") {
            id = try store.createMachine(from: spec, template: template, name: name).id
        }
        reload()
        return id
    }

    func update(for helper: HelperModel) -> (template: MachineTemplate, changes: [String])? {
        guard let template = MachineTemplate.of(helper.machine),
            let changes = helper.spec.update(toward: template.spec)
        else { return nil }
        return (template, changes)
    }

    func upgrade(_ helper: HelperModel) {
        guard let template = update(for: helper)?.template else { return }
        problems.attempt("update \(helper.name)") { try store.upgrade(helper.machine, to: template.spec) }
        reload()
    }

    func rename(_ helper: HelperModel, to name: String) {
        problems.attempt("rename \(helper.name)") { try store.rename(helper.machine, to: name) }
        reload()
    }

    func revise(_ helper: HelperModel, to version: HelperModel.Version) {
        problems.attempt("change \(helper.name)") {
            try store.revise(
                helper.machine, brief: version.brief, examples: version.examples, runner: version.runner)
        }
        reload()
    }

    func edit(_ helper: HelperModel, brief: String) {
        problems.attempt("change \(helper.name)'s brief") { try store.edit(helper.machine, brief: brief) }
        reload()
    }

    func setCriteria(_ helper: HelperModel, _ criteria: Criteria) {
        problems.attempt("save \(helper.name)'s criteria") { try store.setCriteria(helper.machine, criteria) }
        reload()
    }

    func show(_ helper: HelperModel, as view: String) {
        problems.attempt("change \(helper.name)'s view") { try store.show(helper.machine, as: view) }
        reload()
    }

    func setPaused(_ helper: HelperModel, _ paused: Bool) {
        problems.attempt("pause \(helper.name)") { try store.setState(helper.machine, paused ? .paused : .active) }
        reload()
    }

    func delete(_ helper: HelperModel) {
        problems.attempt("delete \(helper.name)") { try store.setState(helper.machine, .deleted) }
        reload()
    }

    private func whatsAppChats(except task: String) -> Set<String> {
        let others = machines.filter { $0.spec.task != task }.compactMap { $0.source as? WhatsAppSource }
        return Set(others.flatMap(\.chats).map(\.jid))
    }

    private func telegramChats(except task: String) -> Set<String> {
        let others = machines.filter { $0.spec.task != task }.compactMap { $0.source as? TelegramSource }
        return Set(others.flatMap(\.chats).map(\.label))
    }

    private func source(for machine: Machine, in folder: Folder?) throws -> any MachineSource {
        switch machine.spec.source {
        case .screenSessions: ScreenSource(store: store)
        case .pageText: try PageSource(store: store, task: machine.task)
        case .mail: MailSource(store: store, capture: capture)
        case .imapMail: try IMAPSource(store: store, capture: capture, task: machine.task, founder: founder)
        case .whatsappChat:
            try WhatsAppSource(
                store: store, capture: capture, task: machine.task, founder: founder,
                container: folder?.whatsAppContainer ?? WhatsAppChatReader.defaultContainer,
                othersReading: { [weak self] in self?.whatsAppChats(except: machine.task) ?? [] })
        case .telegramChat:
            try TelegramSource(
                store: store, capture: capture, account: telegram(for: folder), task: machine.task, founder: founder,
                othersReading: { [weak self] in self?.telegramChats(except: machine.task) ?? [] })
        }
    }
}
