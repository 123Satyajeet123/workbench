import SwiftUI
import WorkbenchCore

struct NoticeRow: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack {
            Label(text, systemImage: "arrow.uturn.backward.circle").foregroundStyle(Tone.attention.color)
            Button("Dismiss", action: dismiss).buttonStyle(.ghost)
        }
    }
}

struct PausedNote: View {
    let model: HelperModel
    @Environment(Crew.self) private var crew

    var body: some View {
        HStack(spacing: Space.s) {
            Label(text, systemImage: "pause.circle")
            Button(folder.map { "Resume \($0.name)" } ?? "Resume") { crew.togglePause(model) }
        }
        .foregroundStyle(Tone.attention.color)
    }

    private var folder: Folder? { model.isPausedByFolder ? crew.folder(of: model) : nil }

    private var text: String {
        guard let folder else { return "\(model.name) is paused. It reads and nudges nothing." }
        return "\(folder.name) is paused, so \(model.name) reads and nudges nothing."
    }
}

struct ActionNotice: View {
    @Environment(ActionsModel.self) private var actions

    var body: some View {
        if let problem = actions.problem {
            ProblemBanner(text: problem, dismiss: actions.dismiss)
        } else if actions.remindersBlocked {
            HStack {
                Text("Reminders is off for Workbench. Turn it on in System Settings, then try again.")
                Button("Open Settings") { SystemSettings.open(pane: .reminders) }
                Button("Dismiss", action: actions.dismiss)
            }
        } else if let notice = actions.notice {
            HStack {
                Label(notice, systemImage: "checkmark.circle").foregroundStyle(Tone.good.color)
                Button("Dismiss", action: actions.dismiss).buttonStyle(.ghost)
            }
        }
    }
}
