import Foundation
import LocalSources
import WorkbenchCore

public enum GitLabGate {
    public static func check(_ policy: CapturePolicy) throws {
        guard policy.mode != .off else { throw ReadError.denied(.captureOff) }
        guard policy.isEnabled(.gitlab) else { throw ReadError.denied(.sourceSwitchedOff) }
    }
}

public enum GitLabTransport {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    public static func get(_ url: URL, token: String, policy: CapturePolicy) async throws -> GitLabResponse {
        try GitLabGate.check(policy)
        guard url.scheme == "https" else { throw GitLabError.badServer }
        var request = URLRequest(url: url)
        request.setValue(token, forHTTPHeaderField: "PRIVATE-TOKEN")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw GitLabError.unreachable(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 { throw GitLabError.badToken }
        guard (200..<300).contains(status) else { throw GitLabError.refused(status) }
        let next = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Next-Page").flatMap { Int($0) }
        return GitLabResponse(body: data, nextPage: next)
    }
}
