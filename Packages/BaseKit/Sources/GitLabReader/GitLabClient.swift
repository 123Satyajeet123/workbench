import Foundation
import WorkbenchCore

public struct GitLabUser: Sendable, Equatable, Decodable {
    public var username: String
    public var name: String
}

public struct GitLabTodo: Sendable, Equatable {
    public var id: Int64
    public var action: String
    public var targetType: String
    public var title: String
    public var reference: String
    public var project: String
    public var author: String
    public var url: String
    public var body: String
    public var createdAt: Date

    public var reason: String { Self.reasons[action] ?? action.replacingOccurrences(of: "_", with: " ").capitalized }

    static let reasons = [
        "assigned": "Assigned to you", "mentioned": "Mentioned you", "directly_addressed": "Asked you",
        "review_requested": "Review requested", "approval_required": "Needs your approval",
        "build_failed": "Pipeline failed", "unmergeable": "Can't be merged", "marked": "Your to-do",
        "merge_train_removed": "Left the merge train", "review_submitted": "Review submitted",
        "member_access_requested": "Access requested",
    ]
}

public struct GitLabResponse: Sendable {
    public var body: Data
    public var nextPage: Int?

    public init(body: Data, nextPage: Int?) {
        self.body = body
        self.nextPage = nextPage
    }
}

public typealias GitLabFetch = @Sendable (URL, String, CapturePolicy) async throws -> GitLabResponse

public struct GitLabClient: Sendable {
    static let pageLimit = 5
    static let finished: Set<String> = ["closed", "merged"]

    let server: String?
    let token: String
    let fetch: GitLabFetch

    public init(
        host: String, token: String,
        fetch: @escaping GitLabFetch = { try await GitLabTransport.get($0, token: $1, policy: $2) }
    ) {
        server = Self.host(host)
        self.token = token
        self.fetch = fetch
    }

    public static func host(_ typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for scheme in ["https://", "http://"] where text.hasPrefix(scheme) { text.removeFirst(scheme.count) }
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty, text.wholeMatch(of: #/[a-z0-9.\-]+(:\d{1,5})?/#) != nil else { return nil }
        return text
    }

    public func user(policy: CapturePolicy) async throws -> GitLabUser {
        try JSONDecoder().decode(GitLabUser.self, from: try await fetch(try url("user"), token, policy).body)
    }

    public func todos(policy: CapturePolicy) async throws -> [GitLabTodo] {
        var found: [GitLabTodo] = []
        var page: Int? = 1
        while let current = page, current <= Self.pageLimit {
            let query = [("state", "pending"), ("per_page", "100"), ("page", String(current))]
            let response = try await fetch(try url("todos", query: query), token, policy)
            found += try Self.todos(in: response.body)
            page = response.nextPage
        }
        return found
    }

    func url(_ path: String, query: [(String, String)] = []) throws -> URL {
        guard let server else { throw GitLabError.badServer }
        var parts = URLComponents()
        parts.scheme = "https"
        let pieces = server.split(separator: ":")
        parts.host = String(pieces[0])
        if pieces.count > 1 { parts.port = Int(pieces[1]) }
        parts.path = "/api/v4/\(path)"
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        guard let url = parts.url else { throw GitLabError.badServer }
        return url
    }

    static func todos(in data: Data) throws -> [GitLabTodo] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let pending = try decoder.decode([Raw].self, from: data).filter { !finished.contains($0.target?.state ?? "") }
        return pending.map { raw in
            let iid = raw.target?.iid.map { raw.targetType == "Issue" ? "#\($0)" : "!\($0)" } ?? ""
            return GitLabTodo(
                id: raw.id, action: raw.actionName, targetType: raw.targetType ?? "",
                title: raw.target?.title ?? raw.body ?? "", reference: iid,
                project: raw.project?.nameWithNamespace ?? raw.project?.name ?? "", author: raw.author?.name ?? "",
                url: raw.targetUrl ?? "", body: raw.body ?? "", createdAt: date(raw.createdAt) ?? .now)
        }
    }

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    private struct Raw: Decodable {
        struct Project: Decodable {
            var name: String?
            var nameWithNamespace: String?
        }

        struct Person: Decodable { var name: String? }

        struct Target: Decodable {
            var iid: Int?
            var title: String?
            var state: String?
        }

        var id: Int64
        var actionName: String
        var targetType: String?
        var body: String?
        var createdAt: String?
        var targetUrl: String?
        var project: Project?
        var author: Person?
        var target: Target?
    }
}

public enum GitLabError: Error, Equatable, LocalizedError {
    case badServer
    case badToken
    case refused(Int)
    case unreachable(String)

    public var errorDescription: String? {
        switch self {
        case .badServer: "The GitLab server name is not valid. Enter it like gitlab.example.com."
        case .badToken: "GitLab did not accept the token. Make a personal access token with the read_api scope."
        case .refused(let status): "GitLab refused the request (HTTP \(status))."
        case .unreachable(let why): "GitLab could not be reached: \(why)"
        }
    }
}
