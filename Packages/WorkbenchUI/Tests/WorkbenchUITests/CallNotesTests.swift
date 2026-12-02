import AVFoundation
import CaptureService
import Foundation
import Synchronization
import Testing
import WorkbenchCore

@testable import WorkbenchUI

private nonisolated final class FakeListener: CallListener {
    let ready: ListenerReadiness
    let said: [String: [TimedText]]
    let fails: Bool
    let heard = Mutex<[String]>([])

    init(ready: ListenerReadiness = .ready, said: [String: [TimedText]] = [:], fails: Bool = false) {
        self.ready = ready
        self.said = said
        self.fails = fails
    }

    func readiness() async -> ListenerReadiness { ready }
    func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        for step in [0.25, 0.5, 1] { progress(step) }
    }

    func segments(_ audio: URL) async throws -> [TimedText] {
        heard.withLock { $0.append(audio.lastPathComponent) }
        if fails { throw CocoaError(.fileReadCorruptFile) }
        return said[audio.lastPathComponent] ?? []
    }
}

private let summaryReply = #"""
    {"summary":"Asha shared the release plan.","decisions":["Ship on Friday"],
     "actions":[{"owner":"Asha","text":"Send the build by Thursday","due":"","quote":"quick update"}]}
    """#

@MainActor struct CallNotesTests {
    private func call(in store: Store, seconds: Double = 2) throws -> Recording {
        let grant = try #require(
            CapturePolicy(switches: [.call: true])
                .authorize(CaptureRequest(kind: .call, label: "com.google.Chrome", liveSession: true), at: Date())
                .grant)
        let recording = try store.startRecording(
            app: "Google Chrome", bundleID: "com.google.Chrome",
            source: CallSource(service: "Google Meet", title: "Weekly sync"), grant: grant)
        for name in ["me-001.m4a", "me-002.m4a", "them-001.m4a"] {
            try silence(seconds, at: recording.folder.appending(path: name))
        }
        try store.finishRecording(recording.id)
        return recording
    }

    private func silence(_ seconds: Double, at url: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let file = try AVAudioFile(
            forWriting: url,
            settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1])
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(16_000 * seconds)))
        buffer.frameLength = buffer.frameCapacity
        try file.write(from: buffer)
    }

    @Test func aFollowUpYouTookOnInACallLandsOnTodayAndItsTickClosesIt() async throws {
        let store = try scratchStore()
        try store.seedMachines(MachineTemplate.seeded.map { ($0.spec, $0.name) })
        _ = try call(in: store)
        let listener = FakeListener(said: [
            "me-001.m4a": [TimedText(start: 0.5, text: "Sure, I will send the deck tonight.")],
            "them-001.m4a": [TimedText(start: 0.2, text: "Can you send the deck?")],
        ])
        let reply = #"""
            {"summary":"Deck.","decisions":[],"actions":[
             {"owner":"Shivansh","text":"Send the deck","due":"","quote":"I will send the deck tonight"},
             {"owner":"Them","text":"Book the room","due":"","quote":"book the room"}]}
            """#
        let notes = CallNotes(
            store: store, listener: listener, founder: { "Shivansh" },
            makeModel: { _ in RecordedModel(ScriptedModel(reply), store: store) })
        let crew = Crew(
            store: store, capture: try CaptureService(store: store), founder: { "Shivansh" }, notifier: FakeNotifier())
        let today = TodayModel(store: store, crew: crew)
        notes.onFollowUps = today.refresh
        await notes.start()

        #expect(today.callFollowUps.map(today.title(of:)) == ["Send the deck"], "words nobody said stay off Today")
        #expect(today.rows.first?.reason == .promised && today.rows.first?.open.first?.task == CallAction.task)
        #expect(ReviewModel(store: store, crew: crew).items.isEmpty, "a call's follow-up is not a machine's finding")

        today.perform(.done, on: today.callFollowUps, text: "Done")
        #expect(
            today.isDone(today.callFollowUps)
                && !today.rows.contains { $0.open.contains { $0.task == CallAction.task } })
    }

    @Test func aCallIsNamedAfterItsCalendarMeetingAndItsOneGuestNamesThem() async throws {
        let store = try scratchStore()
        let recording = try call(in: store)
        let listener = FakeListener(said: ["them-001.m4a": [TimedText(start: 1, text: "Hey, quick update.")]])
        let model = ScriptedModel(summaryReply)
        let asked = Mutex<[DateInterval]>([])
        let intro = Meeting(
            id: "1", calendar: "work", title: "Acme intro", start: recording.startedAt.addingTimeInterval(-60),
            end: recording.startedAt.addingTimeInterval(1800),
            attendees: [.init(name: "", email: "meera@acme.in"), .init(name: "Me", email: "me@x.in", isMe: true)])
        let notes = CallNotes(
            store: store, listener: listener, founder: { "Shivansh" },
            makeModel: { _ in RecordedModel(model, store: store) },
            meetings: { interval in
                asked.withLock { $0.append(interval) }
                return [intro]
            })
        await notes.start()

        let named = try #require(try store.queries.recordings().first)
        #expect(named.source.label == "Google Meet · Acme intro" && named.them == "meera@acme.in")
        let input = try #require(model.inputs.withLock { $0.last })
        #expect(input.contains("Invited: meera@acme.in") && input.contains("meera@acme.in: Hey, quick update."))
        #expect(asked.withLock { $0.first?.contains(recording.startedAt) } == true)

        await notes.processPending()
        #expect(asked.withLock { $0.count } == 1, "a call is looked up once")
    }

    @Test func aCallIsLookedUpAgainLaterWhenTheCalendarCannotBeRead() async throws {
        let store = try scratchStore()
        _ = try call(in: store)
        let notes = CallNotes(store: store, listener: nil, founder: { "" }, meetings: { _ in nil })
        await notes.start()
        #expect(try store.queries.recordings().first?.guests == nil)
    }

    @Test func aSavedCallIsTranscribedAsYouAndThemThenSummarized() async throws {
        let store = try scratchStore()
        let recording = try call(in: store)
        let listener = FakeListener(said: [
            "me-001.m4a": [TimedText(start: 0.5, text: "Hi Asha.")],
            "me-002.m4a": [TimedText(start: 1, text: "Friday then.")],
            "them-001.m4a": [TimedText(start: 1, text: "Hey, quick update.")],
        ])
        let model = ScriptedModel(summaryReply)
        let notes = CallNotes(
            store: store, listener: listener, founder: { "Shivansh" },
            makeModel: { _ in RecordedModel(model, store: store) })
        await notes.start()

        let note = try #require(notes.notes[recording.id])
        let lines = try #require(note.transcript)
        #expect(lines.map(\.speaker) == [.me, .them, .me])
        #expect(lines.last?.text == "Friday then." && abs((lines.last?.start ?? 0) - 3) < 0.25)
        #expect(note.summary?.decisions == ["Ship on Friday"])
        #expect(note.summary?.actions.first?.owner == "Asha")
        let input = try #require(model.inputs.withLock { $0.first })
        #expect(input.contains("Call: Google Meet · Weekly sync"))
        #expect(input.contains("Shivansh (You): Hi Asha."))
        #expect(input.contains("Them: Hey, quick update."))
        #expect(try store.queries.runs().first?.task == CallNotes.task)

        await notes.processPending()
        #expect(listener.heard.withLock { $0.count } == 3 && model.inputs.withLock { $0.count } == 1)
    }

    @Test func aSilentCallSaysSoAndIsNeverSentToTheModel() async throws {
        let store = try scratchStore()
        let recording = try call(in: store)
        let model = ScriptedModel(summaryReply)
        let notes = CallNotes(
            store: store, listener: FakeListener(), founder: { "Shivansh" },
            makeModel: { _ in RecordedModel(model, store: store) })
        await notes.start()
        #expect(notes.notes[recording.id] == CallNote(transcriptError: CallNotes.noSpeech))
        #expect(model.inputs.withLock { $0.isEmpty })
    }

    @Test func aFailedTranscriptCanBeTriedAgain() async throws {
        let store = try scratchStore()
        let recording = try call(in: store)
        let notes = CallNotes(store: store, listener: FakeListener(fails: true), founder: { "" })
        await notes.start()
        #expect(notes.notes[recording.id]?.transcriptError != nil)

        let fixed = CallNotes(
            store: store, listener: FakeListener(said: ["them-001.m4a": [TimedText(start: 0, text: "Bye")]]),
            founder: { "" }, makeModel: { _ in RecordedModel(ScriptedModel(summaryReply), store: store) })
        await fixed.checkSpeech()
        await fixed.retry(recording)
        #expect(fixed.notes[recording.id]?.transcript?.first?.text == "Bye")
        #expect(fixed.notes[recording.id]?.summary != nil)
    }

    @Test func deletingACallDropsItsNotesAndTellsMochi() async throws {
        let store = try scratchStore()
        let recording = try call(in: store)
        let kept = try call(in: store)
        let notes = CallNotes(
            store: store, listener: FakeListener(said: ["them-001.m4a": [TimedText(start: 0, text: "quick update")]]),
            founder: { "" }, makeModel: { _ in RecordedModel(ScriptedModel(summaryReply), store: store) })
        await notes.start()
        #expect(Set(notes.notes.keys) == [recording.id, kept.id])
        var told = 0
        notes.onFollowUps = { told += 1 }

        notes.delete(recording)

        #expect(notes.problem == nil)
        #expect(Set(notes.notes.keys) == [kept.id] && notes.deleted == [recording.id])
        #expect(try store.queries.recordings().map(\.id) == [kept.id])
        #expect(try store.queries.callActions().allSatisfy { $0.scope == String(kept.id) })
        #expect(told == 1)
    }

    @Test func choosingWhisperOffersItsDownloadAndIsRemembered() async throws {
        let store = try scratchStore()
        let defaults = try #require(UserDefaults(suiteName: "engine-\(UUID().uuidString)"))
        #expect(CallEngine.current(in: defaults) == .apple)
        let notes = CallNotes(store: store, listener: FakeListener(), founder: { "" })
        await notes.start()
        #expect(notes.speech == .ready && notes.engine == .apple)

        await notes.use(.whisper, defaults: defaults)
        #expect(notes.engine == .whisper && CallEngine.current(in: defaults) == .whisper)
        #expect(notes.speech == .needsDownload, "no model is on disk in a scratch store")
        #expect(CallEngine.whisper.downloadNote.contains("Hindi"))
        #expect(CallEngine.whisper.downloading(nil) == "Starting the Whisper download…")
        #expect(CallEngine.whisper.downloading(0.424) == "Downloading Whisper · 42% of 630 MB")
        #expect(CallEngine.whisper.downloading(1).hasPrefix("Preparing Whisper"))
        #expect(CallEngine.apple.downloading(0.5) == "Downloading the English speech model…")
    }

    @Test func withoutTheSpeechModelNothingIsTranscribedAndTheDownloadIsOffered() async throws {
        let store = try scratchStore()
        let recording = try call(in: store)
        let listener = FakeListener(ready: .needsDownload)
        let notes = CallNotes(store: store, listener: listener, founder: { "" })
        await notes.start()
        #expect(notes.speech == .needsDownload)
        #expect(notes.notes[recording.id] == nil && listener.heard.withLock { $0.isEmpty })
        await notes.download()
        #expect(notes.downloadProgress == nil && notes.problem == nil, "progress clears once the download ends")

        let old = CallNotes(store: store, listener: nil, founder: { "" })
        await old.start()
        #expect(old.speech == .unavailable("Transcripts need macOS 26 or newer."))
    }
}

@MainActor struct RecordingsPlaceSettingTests {
    @Test func callsGoToTheDefaultFolderUntilTheFounderPicksAnotherAndCanGoBack() throws {
        let store = try scratchStore()
        let documents = scratchFolder().appending(path: "Workbench/Recordings")
        let notes = CallNotes(store: store, listener: nil, founder: { "" }, defaultPlace: documents)
        #expect(notes.savedIn.standardizedFileURL == documents.standardizedFileURL && notes.isDefaultPlace)

        let mine = scratchFolder()
        notes.saveRecordings(in: mine)
        #expect(!notes.isDefaultPlace)
        let again = CallNotes(store: store, listener: nil, founder: { "" }, defaultPlace: documents)
        #expect(again.savedIn.standardizedFileURL == mine.standardizedFileURL)

        again.useDefaultPlace()
        let saved = try store.recordingsPlace()
        #expect(again.isDefaultPlace && saved?.standardizedFileURL == documents.standardizedFileURL)
    }

    @Test func withoutADefaultTheStoreKeepsItsOwnFolder() throws {
        let store = try scratchStore()
        let notes = CallNotes(store: store, listener: nil, founder: { "" })
        let saved = try store.recordingsPlace()
        #expect(notes.savedIn == store.defaultRecordingsPlace && saved == nil)
    }
}
