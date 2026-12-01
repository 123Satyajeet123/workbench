import Foundation
import LocalSources
import Synchronization
import Testing
import WorkbenchCore

@testable import GitLabReader

private func mergeRequest(_ iid: Int, state: String = "opened", status: String? = "not_approved") -> String {
    let detailed = status.map { #","detailed_merge_status":"\#($0)""# } ?? ""
    return #"""
        {"id":9\#(iid),"iid":\#(iid),"title":"Fix login timeout","state":"\#(state)","merge_status":"can_be_merged",
         "web_url":"https://git.hizen.example/hizen/app/-/merge_requests/\#(iid)","updated_at":"2026-11-30T05:30:12.225Z",
         "references":{"full":"hizen/app!\#(iid)"},"reviewers":[{"name":"Asha Rao"},{"name":"Dev"}]\#(detailed)}
        """#
}

private final class FakeServer: Sendable {
    let open: [String]
    let recent: String
    let asked = Mutex<[URL]>([])

    init(open: [String], recent: String) {
        self.open = open
        self.recent = recent
    }

    func fetch(_ url: URL, _ token: String, _ policy: CapturePolicy) async throws -> GitLabResponse {
        try GitLabGate.check(policy)
        asked.withLock { $0.append(url) }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if query.contains(where: { $0.name == "updated_after" }) {
            return GitLabResponse(body: Data(recent.utf8), nextPage: nil)
        }
        let page = Int(query.first { $0.name == "page" }?.value ?? "1") ?? 1
        return GitLabResponse(body: Data(open[page - 1].utf8), nextPage: page < open.count ? page + 1 : nil)
    }
}

struct GitLabMergeRequestsTests {
    @Test func yourOpenMergeRequestsComeWithTheirStatusAndRecentlyFinishedOnesWithTheirEnd() async throws {
        let server = FakeServer(
            open: [
                "[\(mergeRequest(1)),\(mergeRequest(2, status: "mergeable"))]",
                "[\(mergeRequest(3, status: nil))]",
            ],
            recent: "[\(mergeRequest(1)),\(mergeRequest(4, state: "merged")),\(mergeRequest(5, state: "closed"))]")
        let client = GitLabClient(host: "git.hizen.example", token: "secret", fetch: server.fetch)
        let now = try #require(ISO8601DateFormatter().date(from: "2026-11-30T10:00:00Z"))
        let found = try await client.mergeRequests(policy: CapturePolicy(switches: [.gitlab: true]), now: now)

        #expect(found.map(\.reference) == ["hizen/app!1", "hizen/app!2", "hizen/app!3", "hizen/app!4", "hizen/app!5"])
        #expect(found.map(\.status) == ["Waiting for approval", "Ready to merge", "Can be merged", "Merged", "Closed"])
        #expect(found.map(\.isYourMove) == [false, true, true, false, false])
        let first = try #require(found.first)
        #expect(first.title == "Fix login timeout" && first.project == "hizen/app")
        #expect(first.url == "https://git.hizen.example/hizen/app/-/merge_requests/1")
        #expect(first.reviewers == ["Asha Rao", "Dev"])

        let asked = server.asked.withLock { $0 }.map(\.absoluteString)
        #expect(
            asked == [
                "https://git.hizen.example/api/v4/merge_requests?scope=created_by_me&per_page=100&state=opened&page=1",
                "https://git.hizen.example/api/v4/merge_requests?scope=created_by_me&per_page=100&state=opened&page=2",
                "https://git.hizen.example/api/v4/merge_requests?scope=created_by_me&per_page=100&updated_after=2026-11-23T10:00:00Z",
            ])
    }

    @Test func withGitLabSwitchedOffNoMergeRequestIsAsked() async throws {
        let server = FakeServer(open: ["[]"], recent: "[]")
        await #expect(throws: ReadError.denied(.sourceSwitchedOff)) {
            _ = try await GitLabClient(host: "git.hizen.example", token: "secret", fetch: server.fetch)
                .mergeRequests(policy: CapturePolicy())
        }
        #expect(server.asked.withLock { $0 }.isEmpty)
    }
}
