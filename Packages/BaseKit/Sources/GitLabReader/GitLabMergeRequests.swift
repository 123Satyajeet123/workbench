import Foundation
import WorkbenchCore

public struct GitLabMergeRequest: Sendable, Equatable {
    public enum State: String, Sendable { case opened, merged, closed, locked }

    public var reference: String
    public var title: String
    public var project: String
    public var url: String
    public var state: State
    public var mergeStatus: String
    public var reviewers: [String]
    public var updatedAt: Date

    public var status: String {
        switch state {
        case .merged: return "Merged"
        case .closed: return "Closed"
        case .opened, .locked: return Self.statuses[mergeStatus] ?? "Open"
        }
    }

    public var isYourMove: Bool { Self.yourMove.contains(mergeStatus) }

    static let statuses = [
        "mergeable": "Ready to merge", "can_be_merged": "Can be merged", "cannot_be_merged": "Has conflicts",
        "not_approved": "Waiting for approval", "requested_changes": "Changes requested",
        "ci_still_running": "Pipeline running", "ci_must_pass": "Pipeline must pass",
        "discussions_not_resolved": "Unresolved threads", "conflict": "Has conflicts", "need_rebase": "Needs a rebase",
        "draft_status": "Draft", "blocked_status": "Blocked by another merge request", "checking": "Checking",
        "unchecked": "Checking", "preparing": "Checking", "approvals_syncing": "Checking",
    ]

    static let yourMove: Set = [
        "mergeable", "can_be_merged", "cannot_be_merged", "requested_changes", "ci_must_pass",
        "discussions_not_resolved", "conflict", "need_rebase", "draft_status",
    ]
}

extension GitLabClient {
    static let recentDays = 7

    public func mergeRequests(policy: CapturePolicy, now: Date = .now) async throws -> [GitLabMergeRequest] {
        var found: [GitLabMergeRequest] = []
        var page: Int? = 1
        while let current = page, current <= Self.pageLimit {
            let response = try await fetch(
                try url("merge_requests", query: Self.mine + [("state", "opened"), ("page", String(current))]), token,
                policy)
            found += try Self.mergeRequests(in: response.body)
            page = response.nextPage
        }
        let since = now.addingTimeInterval(-Double(Self.recentDays) * 86_400).formatted(.iso8601)
        let recent = try await fetch(
            try url("merge_requests", query: Self.mine + [("updated_after", since)]), token, policy)
        let open = Set(found.map(\.reference))
        return found
            + (try Self.mergeRequests(in: recent.body)).filter { $0.state != .opened && !open.contains($0.reference) }
    }

    private static let mine = [("scope", "created_by_me"), ("per_page", "100")]

    static func mergeRequests(in data: Data) throws -> [GitLabMergeRequest] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([Raw].self, from: data).compactMap { raw in
            guard let state = GitLabMergeRequest.State(rawValue: raw.state) else { return nil }
            let full = raw.references?.full ?? "!\(raw.iid)"
            let project = full.split(separator: "!").first.map(String.init) ?? ""
            return GitLabMergeRequest(
                reference: full, title: raw.title, project: project, url: raw.webUrl ?? "", state: state,
                mergeStatus: raw.detailedMergeStatus ?? raw.mergeStatus ?? "",
                reviewers: (raw.reviewers ?? []).compactMap(\.name), updatedAt: date(raw.updatedAt) ?? .now)
        }
    }

    private struct Raw: Decodable {
        struct References: Decodable { var full: String? }
        struct Person: Decodable { var name: String? }

        var iid: Int
        var title: String
        var state: String
        var webUrl: String?
        var updatedAt: String?
        var detailedMergeStatus: String?
        var mergeStatus: String?
        var references: References?
        var reviewers: [Person]?
    }
}
