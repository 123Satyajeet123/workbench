import CaptureService
import Foundation
import GitLabReader
import Synchronization
import Testing
import WorkbenchCore

@testable import WorkbenchUI

private final class FakeGitLab: Sendable {
    let todos = Mutex<[Int]>([1, 2])
    let mergeRequests = Mutex<[(iid: Int, state: String, status: String)]>([])

    func fetch(_ url: URL, _ token: String, _ policy: CapturePolicy) async throws -> GitLabResponse {
        try GitLabGate.check(policy)
        if token != "good" { throw GitLabError.badToken }
        if url.path.hasSuffix("/user") {
            return GitLabResponse(body: Data(#"{"username":"kabir","name":"Kabir"}"#.utf8), nextPage: nil)
        }
        if url.path.hasSuffix("/merge_requests") {
            let opened = url.query?.contains("state=opened") == true
            let rows = mergeRequests.withLock { $0 }.filter { ($0.state == "opened") == opened }.map { request in
                #"{"iid":\#(request.iid),"title":"Add retries","state":"\#(request.state)","detailed_merge_status":"\#(request.status)","web_url":"https://git.hizen.example/hizen/app/-/merge_requests/\#(request.iid)","updated_at":"2026-11-30T05:30:12Z","references":{"full":"hizen/app!\#(request.iid)"},"reviewers":[{"name":"Asha Rao"}]}"#
            }
            return GitLabResponse(body: Data("[\(rows.joined(separator: ","))]".utf8), nextPage: nil)
        }
        let items = todos.withLock { $0 }.map { id in
            #"{"id":\#(id),"action_name":"review_requested","target_type":"MergeRequest","body":"Please review","created_at":"2026-11-30T05:30:12Z","target_url":"https://git.hizen.example/app/-/merge_requests/\#(id)","project":{"name_with_namespace":"Hizen / app"},"author":{"name":"Asha Rao"},"target":{"iid":\#(id),"title":"Fix login timeout"}}"#
        }
        return GitLabResponse(body: Data("[\(items.joined(separator: ","))]".utf8), nextPage: nil)
    }
}

@MainActor struct GitLabModelTests {
    private struct Setup {
        let store: Store
        let crew: Crew
        let gitlab: GitLabModel
        let today: TodayModel
        let server: FakeGitLab
        let secrets: MemorySecrets
        let capture: CaptureService
    }

    private func setup() throws -> Setup {
        let store = try scratchStore()
        try store.seedMachines(MachineTemplate.seeded.map { ($0.spec, $0.name) })
        let capture = try CaptureService(store: store)
        let crew = Crew(store: store, capture: capture, founder: { "Kabir" })
        let server = FakeGitLab()
        let secrets = MemorySecrets()
        let gitlab = GitLabModel(store: store, capture: capture, crew: crew, secrets: secrets, fetch: server.fetch)
        let today = TodayModel(store: store, crew: crew)
        gitlab.onChange = { today.refresh() }
        return Setup(
            store: store, crew: crew, gitlab: gitlab, today: today, server: server, secrets: secrets, capture: capture)
    }

    @Test func aConnectedGitLabPutsItsToDosInItsFolderAndClosesThemWhenGitLabDoes() async throws {
        let day = try setup()
        let hizen = try #require(day.crew.createFolder(named: "Hizen"))
        _ = try #require(day.crew.createFolder(named: "Navabrava"))
        try await day.gitlab.connect(hizen, host: "https://git.hizen.example/", token: " good ")
        #expect(day.secrets.read("gitlab.\(hizen.id)") == "good" && day.capture.policy.isEnabled(.gitlab))
        let folder = try #require(day.crew.folders.first)
        #expect(folder.gitlabHost == "git.hizen.example" && folder.gitlabUser == "kabir")
        guard case .synced(let count, _, _)? = day.gitlab.status[hizen.id] else {
            Issue.record("not synced: \(String(describing: day.gitlab.status[hizen.id]))")
            return
        }
        #expect(count == 2)

        let rows = try #require(day.today.scope(hizen.id)?.rows)
        #expect(rows.map { day.today.title(of: $0.open[0]) } == ["Fix login timeout !1", "Fix login timeout !2"])
        #expect(rows.allSatisfy { $0.reason == .asks && $0.open[0]["reason"] == "Review requested" })
        #expect(day.today.scopes.first { $0.name == "Navabrava" }?.tasks.isEmpty == true)
        #expect(day.today.rows.count == 2)

        day.server.todos.withLock { $0 = [2] }
        await day.gitlab.sync()
        #expect(day.today.scope(hizen.id)?.rows.map { day.today.title(of: $0.open[0]) } == ["Fix login timeout !2"])

        day.today.perform(.done, on: try #require(day.today.rows.first?.open), text: "Done")
        await day.gitlab.sync()
        #expect(day.today.tasks.isEmpty, "done in Mochi stays done")
    }

    @Test func yourMergeRequestWaitsOnReviewersThenAsksYouAndClosesWhenMerged() async throws {
        let day = try setup()
        day.server.todos.withLock { $0 = [] }
        day.server.mergeRequests.withLock { $0 = [(7, "opened", "not_approved")] }
        let hizen = try #require(day.crew.createFolder(named: "Hizen"))
        try await day.gitlab.connect(hizen, host: "git.hizen.example", token: "good")
        #expect(day.gitlab.status[hizen.id].map { if case .synced(0, 1, _) = $0 { true } else { false } } == true)
        let waiting = try #require(day.today.scope(hizen.id)?.tasks.waiting.first)
        #expect(day.today.title(of: waiting.open[0]) == "Add retries !7" && waiting.reason == .waiting)
        #expect(waiting.open[0]["reason"] == "Waiting for approval" && waiting.open[0]["person"] == "Asha Rao")

        day.server.mergeRequests.withLock { $0 = [(7, "opened", "mergeable")] }
        await day.gitlab.sync()
        let ready = try #require(day.today.scope(hizen.id)?.rows.first)
        #expect(ready.reason == .asks && ready.open[0]["reason"] == "Ready to merge")

        day.server.mergeRequests.withLock { $0 = [(7, "merged", "not_open")] }
        await day.gitlab.sync()
        #expect(day.today.scope(hizen.id)?.tasks.isEmpty == true)
    }

    @Test func aBadTokenSavesNothingAndSwitchedOffSaysSo() async throws {
        let day = try setup()
        let hizen = try #require(day.crew.createFolder(named: "Hizen"))
        await #expect(throws: GitLabError.badToken) {
            try await day.gitlab.connect(hizen, host: "git.hizen.example", token: "wrong")
        }
        #expect(day.secrets.read("gitlab.\(hizen.id)") == nil && day.crew.folders.first?.gitlabHost == nil)

        try await day.gitlab.connect(hizen, host: "git.hizen.example", token: "good")
        try day.capture.update { $0.switches[.gitlab] = false }
        await day.gitlab.sync()
        #expect(day.gitlab.status[hizen.id] == .failed("GitLab is switched off in Settings › Sources."))
    }
}
