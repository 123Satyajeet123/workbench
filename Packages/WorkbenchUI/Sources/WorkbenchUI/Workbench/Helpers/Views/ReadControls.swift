import SwiftUI
import WorkbenchCore

struct ReadBar: View {
    let model: HelperModel
    @Environment(CaptureSettings.self) private var capture

    var body: some View {
        HStack(spacing: Space.m) {
            Button("Read now") { Task { await model.read() } }
                .buttonStyle(.primary)
                .disabled(
                    model.phase == .reading || hasNothingToRead || model.isPaused
                        || capture.switchedOff(model.spec.source.kind) != nil)
            ReadPhaseLabel(phase: model.phase, items: model.spec.itemsNoun, droppedBecause: "not backed by the source")
            Spacer()
            ViewPicker(model: model)
        }
    }

    private var hasNothingToRead: Bool {
        if let screen = model.source as? ScreenSource { return screen.sessions.isEmpty }
        if let pages = model.source as? PageSource { return pages.pageReading.pages.isEmpty }
        if let mail = model.source as? MailSource { return mail.mailReading.parts.isEmpty }
        return false
    }
}

struct SwitchedOffNote: View {
    let model: HelperModel
    @Environment(CaptureSettings.self) private var capture

    var body: some View {
        if let source = capture.switchedOff(model.spec.source.kind) {
            HStack(spacing: Space.m) {
                Label(
                    "\(source.name) is switched off in Settings › Sources, so \(model.name) reads nothing.",
                    systemImage: "pause.circle")
                Spacer(minLength: Space.s)
                Button("Turn on \(source.name)") {
                    capture.set(source.source, on: true)
                    Task { await model.read() }
                }
                .buttonStyle(.primary)
            }
            .foregroundStyle(Tone.attention.color)
        }
    }
}

extension CaptureSettings {
    func switchedOff(_ kind: SourceKind) -> CaptureSource? {
        guard ![.screen, .screenText].contains(kind), !isOn(kind) else { return nil }
        return CaptureSource.all.first { $0.source == kind }
    }
}

struct ReadNote: View {
    let model: HelperModel
    @Environment(ModelSettings.self) private var models
    @Environment(CaptureSettings.self) private var capture

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(note).textStyle(.callout).foregroundStyle(.supporting)
            if model.source is ScreenSource, !capture.isOn(.screen) {
                Button("Turn on Screen") { capture.set(.screen, on: true) }
                    .help("Workbench keeps which app, window and page you are in. Never pixels or keystrokes.")
            }
            if let source = model.source as? WhatsAppSource {
                Button("Change chats", action: source.change)
            }
            if let source = model.source as? TelegramSource {
                HStack {
                    Button("Change chats", action: source.change)
                    Button("Stop reading Telegram") { model.attempt("stop reading Telegram", source.stopReading) }
                }
            }
            if let source = model.source as? IMAPSource {
                HStack {
                    Button("Change mailboxes") {
                        Task {
                            do { try await source.change() } catch {
                                model.problems.report("list the mailboxes", error)
                            }
                        }
                    }
                    Button("Sign out of mail") { model.attempt("sign out of mail", source.signOut) }
                }
            }
            if let source = model.source as? PageSource {
                HStack {
                    if !capture.isOn(.screenText) {
                        Button("Turn on Screen text") { capture.set(.screenText, on: true) }
                    }
                    Button("Change sites") { model.attempt("clear the sites") { try source.choose("") } }
                }
            }
        }
    }

    private var note: String {
        if let screen = model.source as? ScreenSource { return screenNote(screen) }
        if let pages = model.source as? PageSource { return pageNote(pages) }
        if let mail = model.source as? MailSource { return mailNote(mail) }
        if model.source is IMAPSource {
            return
                "Reading fetches this day's mail from the chosen mailboxes, leaves out newsletters and automatic mail, and sends the rest to \(models.choice.title). Mail stays unread on the server."
        }
        if let telegram = model.source as? TelegramSource, !telegram.chats.isEmpty {
            let names = telegram.chats.map(\.title).formatted(.list(type: .and))
            return
                "Reading sends this day's messages of \(names) to \(models.choice.title). Everyone in each chat agreed. If anyone stops agreeing, stop reading that chat."
        }
        return
            "Reading sends this day's messages, and the text in its photos (read on this Mac), to \(models.choice.title). Each call is listed on the Usage page."
    }

    private func pageNote(_ source: PageSource) -> String {
        let reading = source.pageReading
        guard !reading.pages.isEmpty else {
            return
                "No page text from these sites on this day. Pages come from the Workbench browser extension while Screen text is on."
        }
        let left =
            reading.leftOut == 0 ? "" : " \(reading.leftOut) later pages are past the size limit and are left out."
        return "\(reading.pages.count) page views. Reading sends their text to \(models.choice.title).\(left)"
    }

    private func mailNote(_ source: MailSource) -> String {
        let reading = source.mailReading
        let label = source.labels.joined(separator: ", ")
        guard !reading.parts.isEmpty else {
            return
                "No mail from \(label) on this day. Threads come from the Workbench browser extension while you open them in \(label) in Gmail."
        }
        let left =
            reading.leftOut == 0 ? "" : " \(reading.leftOut) later parts are past the size limit and are left out."
        return
            "\(source.threadsOpened) threads opened in \(label); \(reading.parts.count) messages and deck pages. Reading sends their text to \(models.choice.title).\(left) Threads you never opened cannot be seen."
    }

    private func screenNote(_ source: ScreenSource) -> String {
        guard !source.sessions.isEmpty else {
            return capture.isOn(.screen)
                ? "Screen is on. The timeline fills as you work; read the day later."
                : "Screen is off, so there is no timeline yet. Turning it on keeps which app, window and page you are in; never pixels or keystrokes."
        }
        let minutes = source.sessions.reduce(0) { $0 + $1.minutes }
        return
            "\(source.sessions.count) windows, \(minutes / 60) h \(minutes % 60) min on screen. Reading sends their titles and addresses to \(models.choice.title); never the text on screen."
    }
}
