import Foundation
import LocalSources
import Network
import Synchronization
import WorkbenchCore

public enum MailGate {
    public static func check(_ policy: CapturePolicy) throws {
        guard policy.mode != .off else { throw ReadError.denied(.captureOff) }
        guard policy.isEnabled(.mail) else { throw ReadError.denied(.sourceSwitchedOff) }
    }
}

public protocol IMAPLink: Sendable {
    func send(_ data: Data) async throws
    func receive() async throws -> Data
    func close()
}

public final class TLSLink: IMAPLink {
    static let wait: Duration = .seconds(30)

    private let connection: NWConnection

    private init(_ connection: NWConnection) { self.connection = connection }

    public static func open(_ account: IMAPAccount, policy: CapturePolicy) async throws -> any IMAPLink {
        try MailGate.check(policy)
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: account.port)), !account.host.isEmpty else {
            throw IMAPError.unreachable("the server name or port is not valid")
        }
        let connection = NWConnection(host: NWEndpoint.Host(account.host), port: port, using: .tls)
        let link = TLSLink(connection)
        try await link.timed {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                let once = Flag()
                connection.stateUpdateHandler = { state in
                    let result: Result<Void, any Error>?
                    switch state {
                    case .ready: result = .success(())
                    case .failed(let error), .waiting(let error):
                        result = .failure(IMAPError.unreachable(error.localizedDescription))
                    case .cancelled: result = .failure(IMAPError.closed)
                    default: result = nil
                    }
                    if let result, once.raise() { done.resume(with: result) }
                }
                connection.start(queue: .global())
            }
        }
        return link
    }

    public func send(_ data: Data) async throws {
        try await timed { [connection] in
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                connection.send(
                    content: data,
                    completion: .contentProcessed { error in
                        if let error {
                            done.resume(throwing: IMAPError.unreachable(error.localizedDescription))
                        } else {
                            done.resume()
                        }
                    })
            }
        }
    }

    public func receive() async throws -> Data {
        try await timed { [connection] in
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, any Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, error in
                    if let error {
                        done.resume(throwing: IMAPError.unreachable(error.localizedDescription))
                    } else {
                        done.resume(returning: data ?? Data())
                    }
                }
            }
        }
    }

    public func close() { connection.cancel() }

    private func timed<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let fired = Flag()
        let timer = Task { [connection] in
            try await Task.sleep(for: Self.wait)
            _ = fired.raise()
            connection.cancel()
        }
        defer { timer.cancel() }
        do {
            return try await work()
        } catch {
            if fired.isRaised { throw IMAPError.timedOut }
            throw error
        }
    }
}

final class Flag: Sendable {
    private let state = Mutex(false)

    func raise() -> Bool {
        state.withLock { was in
            defer { was = true }
            return !was
        }
    }

    var isRaised: Bool { state.withLock { $0 } }
}
