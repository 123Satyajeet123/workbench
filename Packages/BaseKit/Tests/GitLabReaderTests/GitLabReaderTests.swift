import Foundation
import LocalSources
import Synchronization
import Testing
import WorkbenchCore

@testable import GitLabReader

private let gitlabOn = CapturePolicy(switches: [.gitlab: true])

private func todo(
    _ id: Int, action: String, type: String = "MergeRequest", iid: Int = 42, targetState: String = "opened"
) -> String {
    #"""
    {"id":\#(id),"action_name":"\#(action)","target_type":"\#(type)","state":"pending","body":"Can you review the timeout fix?",
     "created_at":"2026-11-30T05:30:12.225Z","target_url":"https://git.hizen.example/app/-/merge_requests/\#(iid)",
     "project":{"name":"app","name_with_namespace":"Hizen / app"},"author":{"name":"Asha Rao","username":"asha"},
     "target":{"iid":\#(iid),"title":"Fix login timeout","state":"\#(targetState)"}}
    """#
}

private final class FakeServer: Sendable {
    let pages: [String]
    let asked = Mutex<[String]>([])

    init(_ pages: [String]) { self.pages = pages }

    func fetch(_ url: URL, _ token: String, _ policy: CapturePolicy) async throws -> GitLabResponse {
        try GitLabGate.check(policy)
        asked.withLock { $0.append(url.absoluteString) }
        if token == "bad" { throw GitLabError.badToken }
        if url.path.hasSuffix("/user") {
            return GitLabResponse(body: Data(#"{"username":"kabir","name":"Kabir"}"#.utf8), nextPage: nil)
        }
        let page =
            Int(
                URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "page" }?.value
                    ?? "1") ?? 1
        return GitLabResponse(body: Data(pages[page - 1].utf8), nextPage: page < pages.count ? page + 1 : nil)
    }
}

struct GitLabReaderTests {
    @Test func pendingToDosAreReadAcrossPagesWithTheirReasonAndLink() async throws {
        let server = FakeServer([
            "[\(todo(1, action: "review_requested")),\(todo(2, action: "mentioned", type: "Issue", iid: 7))]",
            "[\(todo(3, action: "build_failed"))]",
        ])
        let client = GitLabClient(host: "https://git.hizen.example/", token: "secret", fetch: server.fetch)
        let todos = try await client.todos(policy: gitlabOn)
        #expect(todos.map(\.id) == [1, 2, 3])
        let first = try #require(todos.first)
        #expect(first.reason == "Review requested" && first.title == "Fix login timeout" && first.reference == "!42")
        #expect(first.project == "Hizen / app" && first.author == "Asha Rao")
        #expect(first.url == "https://git.hizen.example/app/-/merge_requests/42")
        #expect(
            todos[1].reference == "#7" && todos[1].reason == "Mentioned you" && todos[2].reason == "Pipeline failed")
        let sent = try #require(ISO8601DateFormatter().date(from: "2026-11-30T05:30:12Z"))
        #expect(abs(first.createdAt.timeIntervalSince(sent) - 0.225) < 0.001)
        let asked = server.asked.withLock { $0 }
        #expect(
            asked.first?.hasPrefix("https://git.hizen.example/api/v4/todos?state=pending&per_page=100&page=1") == true)
        #expect(asked.count == 2)
    }

    @Test func aToDoOnAMergedOrClosedTargetIsNotPending() async throws {
        let server = FakeServer([
            "[\(todo(1, action: "review_requested", targetState: "merged")),"
                + "\(todo(2, action: "mentioned", type: "Issue", iid: 7, targetState: "closed")),"
                + "\(todo(3, action: "assigned", iid: 8))]"
        ])
        let client = GitLabClient(host: "git.hizen.example", token: "secret", fetch: server.fetch)
        #expect(try await client.todos(policy: gitlabOn).map(\.id) == [3])
    }

    @Test func connectingNamesTheUserAndABadTokenSaysSo() async throws {
        let server = FakeServer([])
        #expect(
            try await GitLabClient(host: "git.hizen.example", token: "secret", fetch: server.fetch).user(
                policy: gitlabOn
            ).username == "kabir")
        await #expect(throws: GitLabError.badToken) {
            _ = try await GitLabClient(host: "git.hizen.example", token: "bad", fetch: server.fetch).user(
                policy: gitlabOn)
        }
    }

    @Test func withGitLabSwitchedOffNothingIsAsked() async throws {
        let server = FakeServer(["[]"])
        await #expect(throws: ReadError.denied(.sourceSwitchedOff)) {
            _ = try await GitLabClient(host: "git.hizen.example", token: "secret", fetch: server.fetch).todos(
                policy: CapturePolicy())
        }
        #expect(server.asked.withLock { $0 }.isEmpty)
    }

    @Test func aServerNameIsCleanedAndABadOneRefused() {
        #expect(GitLabClient.host("  https://git.hizen.example/ ") == "git.hizen.example")
        #expect(GitLabClient.host("git.hizen.example:8443/") == "git.hizen.example:8443")
        #expect(GitLabClient.host("") == nil && GitLabClient.host("has space.example") == nil)
    }
}
