import Foundation
import WhisperListener
import WorkbenchCore

enum CallEngine: String, CaseIterable {
    case apple, whisper

    static let key = "calls.engine"

    static func current(in defaults: UserDefaults) -> CallEngine {
        defaults.string(forKey: key).flatMap(CallEngine.init(rawValue:)) ?? .apple
    }

    var title: String {
        switch self {
        case .apple: "Apple (English)"
        case .whisper: "Whisper (English and Hindi)"
        }
    }

    var downloadNote: String {
        switch self {
        case .apple: "Transcripts use Apple's English speech model, which runs on this Mac. It's a one-time download."
        case .whisper:
            "Whisper transcribes English, Hindi and both mixed in one call, on this Mac. It's a one-time \(WhisperTranscriber.size) download."
        }
    }

    var modelName: String { self == .apple ? "The English speech model" : "Whisper" }

    func downloading(_ progress: Double?) -> String {
        switch (self, progress) {
        case (.apple, _): "Downloading the English speech model…"
        case (.whisper, nil): "Starting the Whisper download…"
        case (.whisper, let done?) where done >= 1: "Preparing Whisper for this Mac. This can take a minute…"
        case (.whisper, let done?):
            "Downloading Whisper · \(Int(done * 100))% of \(WhisperTranscriber.size)"
        }
    }

    func listener(in folder: URL) -> (any CallListener)? {
        switch self {
        case .apple: CallNotes.appleListener()
        case .whisper: WhisperCallListener(transcriber: WhisperTranscriber(base: folder.appending(path: "Whisper")))
        }
    }
}

nonisolated struct WhisperCallListener: CallListener {
    let transcriber: WhisperTranscriber

    func readiness() async -> ListenerReadiness { transcriber.isInstalled ? .ready : .needsDownload }

    func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        try await transcriber.install(progress: progress)
    }

    func segments(_ audio: URL) async throws -> [TimedText] { try await transcriber.segments(audio) }
}
