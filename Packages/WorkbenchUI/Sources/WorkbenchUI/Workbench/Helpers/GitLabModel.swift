import CaptureService
import Foundation
import GitLabReader
import LocalSources
import Observation
import WorkbenchCore

@Observable
final class GitLabModel {
    enum Status: Equatable {
        case synced(count: Int, mergeRequests: Int, at: Date)
        case failed(String)
    }

    static let every: Duration = .seconds(300)

    private(set) var status: [String: Status] = [:]
    @ObservationIgnored var onChange: () -> Void = {}

    @ObservationIgnored private let store: Store
    @ObservationIgnored private let capture: CaptureService
    @ObservationIgnored private let crew: Crew
    @ObservationIgnored private let secrets: SecretStore
    @ObservationIgnored private let fetch: GitLabFetch?
    @ObservationIgnored private var tokens: [String: String] = [:]
    @ObservationIgnored private let ticker = Ticker()

    init(
        store: Store, capture: CaptureService, crew: Crew, secrets: SecretStore = KeychainSecrets(),
        fetch: GitLabFetch? = nil
    ) {
        self.store = store
        self.capture = capture
        self.crew = crew
        self.secrets = secrets
        self.fetch = fetch
    }

    static func secretName(_ folder: Folder) -> String { "gitlab.\(folder.id)" }

    func start() { ticker.start(every: Self.every) { [weak self] in await self?.sync() } }

    func connect(_ folder: Folder, host: String, token: String) async throws {
        guard let server = GitLabClient.host(host) else { throw GitLabError.badServer }
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !capture.policy.isEnabled(.gitlab) { try capture.update { $0.switches[.gitlab] = true } }
        let user = try await client(server, token).user(policy: capture.policy)
        try secrets.save(token, as: Self.secretName(folder))
        tokens[folder.id] = token
        crew.setGitLab(folder, host: server, user: user.username)
        await sync(folder.id)
    }

    func disconnect(_ folder: Folder) {
        try? secrets.remove(Self.secretName(folder))
        tokens[folder.id] = nil
        status[folder.id] = nil
        crew.setGitLab(folder, host: nil, user: nil)
    }

    func sync() async {
        for folder in crew.folders where folder.gitlabHost != nil { await sync(folder.id) }
    }

    private func sync(_ id: String) async {
        guard let folder = crew.folders.first(where: { $0.id == id }), let host = folder.gitlabHost else { return }
        guard let token = tokens[id] ?? secrets.read(Self.secretName(folder)) else {
            status[id] = .failed("No GitLab token is saved for \(folder.name). Connect again in its Logins.")
            return
        }
        tokens[id] = token
        do {
            let client = client(host, token)
            let todos = try await client.todos(policy: capture.policy)
            let mergeRequests = try await client.mergeRequests(policy: capture.policy, now: store.clock())
            let entries = todos.map {
                GitLabEntry(
                    id: $0.id, reason: $0.reason, title: $0.title, reference: $0.reference, project: $0.project,
                    author: $0.author, url: $0.url, body: $0.body, createdAt: $0.createdAt)
            }
            let grant = try await store.grant(for: .gitlab, at: store.clock())
            let result = try store.syncGitLab(entries, folder: id, grant: grant)
            let mine = try store.syncGitLabMergeRequests(
                mergeRequests.map(Self.entry), folder: id, grant: grant)
            status[id] = .synced(
                count: todos.count, mergeRequests: mergeRequests.count { $0.state == .opened }, at: store.clock())
            if result.added + result.closed + mine.added + mine.changed + mine.closed > 0 { onChange() }
        } catch ReadError.denied(.sourceSwitchedOff) {
            status[id] = .failed("GitLab is switched off in Settings › Sources.")
        } catch {
            status[id] = .failed(error.localizedDescription)
        }
    }

    static func entry(_ request: GitLabMergeRequest) -> GitLabMergeEntry {
        GitLabMergeEntry(
            reference: request.reference, title: request.title, project: request.project, url: request.url,
            status: request.status, isYourMove: request.isYourMove,
            end: request.state == .merged ? .merged : request.state == .closed ? .closed : nil,
            reviewers: request.reviewers, updatedAt: request.updatedAt)
    }

    private func client(_ host: String, _ token: String) -> GitLabClient {
        fetch.map { GitLabClient(host: host, token: token, fetch: $0) } ?? GitLabClient(host: host, token: token)
    }
}
