import Foundation
import WhisperKit
import WorkbenchCore

public struct WhisperUnavailable: LocalizedError {
    public var errorDescription: String? { "The Whisper model is not downloaded yet." }
}

public actor WhisperTranscriber {
    public static let variant = "openai_whisper-large-v3-v20240930_turbo_632MB"
    public static let size = "630 MB"

    public nonisolated let base: URL
    private var kit: WhisperKit?

    public init(base: URL) { self.base = base }

    nonisolated var modelFolder: URL { base.appending(path: "models/argmaxinc/whisperkit-coreml/\(Self.variant)") }
    nonisolated var marker: URL { base.appending(path: "\(Self.variant).ready") }

    public nonisolated var isInstalled: Bool { FileManager.default.fileExists(atPath: marker.path) }

    public func install(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let folder = try await WhisperKit.download(variant: Self.variant, downloadBase: base) {
            progress(min($0.fractionCompleted, 0.99))
        }
        progress(1)
        kit = try await WhisperKit(config(folder: folder))
        try Data().write(to: marker)
    }

    public func segments(_ audio: URL) async throws -> [TimedText] {
        let kit = try await loaded()
        let options = DecodingOptions(
            task: .transcribe, language: nil, detectLanguage: true, skipSpecialTokens: true, chunkingStrategy: .vad)
        let results = try await kit.transcribe(audioPath: audio.path, decodeOptions: options)
        return results.flatMap(\.segments).compactMap { segment in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : TimedText(start: TimeInterval(segment.start), text: text)
        }
    }

    private func loaded() async throws -> WhisperKit {
        if let kit { return kit }
        guard isInstalled else { throw WhisperUnavailable() }
        let made = try await WhisperKit(config(folder: modelFolder))
        kit = made
        return made
    }

    private nonisolated func config(folder: URL) -> WhisperKitConfig {
        WhisperKitConfig(
            downloadBase: base, modelFolder: folder.path, tokenizerFolder: base, verbose: false, logLevel: .none,
            prewarm: true, load: true, download: false)
    }
}
