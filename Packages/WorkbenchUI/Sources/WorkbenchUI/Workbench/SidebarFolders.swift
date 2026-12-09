import SwiftUI
import TelegramReader

enum FolderNaming: Identifiable {
    case new(moving: HelperModel?)
    case rename(Folder)

    var id: String {
        switch self {
        case .new(let helper): "new-\(helper?.machine.id ?? 0)"
        case .rename(let folder): "rename-\(folder.id)"
        }
    }

    var title: String {
        switch self {
        case .new: "New folder"
        case .rename(let folder): "Rename \(folder.name)"
        }
    }

    var action: String {
        switch self {
        case .new: "Add"
        case .rename: "Rename"
        }
    }

    var name: String {
        switch self {
        case .new: ""
        case .rename(let folder): folder.name
        }
    }
}

struct SidebarFolderRow: View {
    let folder: Folder
    let isRail: Bool
    @Environment(Crew.self) private var crew

    var body: some View {
        if isRail {
            Divider().padding(.horizontal, Space.xs).padding(.vertical, Space.s).help(folder.name)
        } else {
            HStack(spacing: Space.s) {
                Image(systemName: folder.isPaused ? "folder.badge.minus" : "folder")
                    .font(.system(size: 14)).foregroundStyle(.sidebarIcon).frame(width: 20)
                Text(folder.name).textStyle(.callout, weight: .semibold).lineLimit(1)
                    .foregroundStyle(folder.isPaused ? Color.sidebarLabel : .primary)
                Spacer(minLength: Space.s)
                Toggle(
                    folder.isPaused ? "Resume \(folder.name)" : "Pause \(folder.name)",
                    isOn: Binding(get: { !folder.isPaused }, set: { crew.setPaused(folder, !$0) })
                )
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                .help(
                    folder.isPaused
                        ? "\(folder.name) is paused. Turn on to resume its machines."
                        : "Pause every machine in \(folder.name)")
            }
            .padding(.horizontal, Space.s)
            .padding(.top, Space.s)
            .frame(minHeight: 30)
            .contentShape(.rect)
        }
    }
}

struct LoginsRequest: Identifiable {
    let folder: Folder
    var showsGitLab = false

    var id: String { folder.id }
}

struct FolderLoginsSheet: View {
    let id: String
    var showsGitLab = false
    @Environment(Crew.self) private var crew
    @Environment(GitLabModel.self) private var gitlab
    @Environment(\.dismiss) private var dismiss
    @State private var gitlabHost = ""
    @State private var gitlabToken = ""
    @State private var isConnecting = false
    @State private var gitlabProblem: String?

    var body: some View {
        if let folder = crew.folders.first(where: { $0.id == id }) {
            VStack(spacing: 0) {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: Space.l) {
                            Text("\(folder.name)'s logins").textStyle(.title2, weight: .bold)
                            Text(
                                "The machines in \(folder.name) read with these. Machines in other folders are not affected."
                            )
                            .foregroundStyle(.supporting)
                            telegram(folder)
                            whatsApp(folder)
                            gitLab(folder).id("gitlab")
                        }
                        .padding(Space.l)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onAppear { if showsGitLab { reader.scrollTo("gitlab", anchor: .top) } }
                }
                Divider()
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
                }
                .padding(Space.m)
            }
            .frame(width: 480, height: 560)
        }
    }

    private func telegram(_ folder: Folder) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Telegram").textStyle(.headline)
            Picker(
                "Telegram", selection: Binding(get: { folder.ownsTelegram }, set: { crew.setOwnsTelegram(folder, $0) })
            ) {
                Text("The shared Telegram login").tag(false)
                Text("Its own Telegram login").tag(true)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            Text(Self.status(crew.telegram(for: folder).login, owns: folder.ownsTelegram))
                .textStyle(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func whatsApp(_ folder: Folder) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("WhatsApp").textStyle(.headline)
            Picker(
                "WhatsApp",
                selection: Binding(
                    get: { folder.readsWhatsAppBusiness }, set: { crew.setReadsWhatsAppBusiness(folder, $0) })
            ) {
                Text("WhatsApp").tag(false)
                Text("WhatsApp Business").tag(true)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            if !FileManager.default.fileExists(
                atPath: folder.whatsAppContainer.appending(path: "ChatStorage.sqlite").path)
            {
                Text(
                    folder.readsWhatsAppBusiness
                        ? "WhatsApp Business is not signed in on this Mac yet. Install it and sign in with the other number."
                        : "WhatsApp is not signed in on this Mac yet."
                )
                .textStyle(.callout).foregroundStyle(Tone.attention.color).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func gitLab(_ folder: Folder) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("GitLab").textStyle(.headline)
            if let host = folder.gitlabHost {
                Text("Connected to \(host) as @\(folder.gitlabUser ?? "")").fixedSize(horizontal: false, vertical: true)
                switch gitlab.status[folder.id] {
                case .synced(let count, let mergeRequests, let at):
                    Text(
                        "\(count) to-do\(count == 1 ? "" : "s") · \(mergeRequests) open merge request\(mergeRequests == 1 ? "" : "s") of yours · checked \(at.formatted(date: .omitted, time: .shortened))"
                    )
                    .textStyle(.callout).foregroundStyle(.supporting)
                case .failed(let why):
                    Text(why).textStyle(.callout).foregroundStyle(Tone.bad.color)
                        .fixedSize(horizontal: false, vertical: true)
                case nil:
                    Text("Checks on each refresh.").textStyle(.callout).foregroundStyle(.supporting)
                }
                HStack {
                    Button("Check now") { Task { await gitlab.sync() } }
                    Button("Disconnect") { gitlab.disconnect(folder) }
                }
            } else {
                TextField("GitLab server", text: $gitlabHost, prompt: Text("gitlab.yourcompany.com"))
                SecureField("Personal access token", text: $gitlabToken, prompt: Text("Token with the read_api scope"))
                Text(
                    "Make a personal access token in GitLab › Preferences › Access tokens with only the read_api scope. It is kept in your Mac's Keychain, and Workbench only reads your to-dos."
                )
                .textStyle(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(isConnecting ? "Connecting…" : "Connect") { connect(folder) }
                        .disabled(isConnecting || gitlabHost.isEmpty || gitlabToken.isEmpty)
                    if isConnecting { ProgressView().controlSize(.small) }
                }
                if let gitlabProblem {
                    Text(gitlabProblem).textStyle(.callout).foregroundStyle(Tone.bad.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func connect(_ folder: Folder) {
        isConnecting = true
        gitlabProblem = nil
        Task {
            do {
                try await gitlab.connect(folder, host: gitlabHost, token: gitlabToken)
                gitlabToken = ""
            } catch {
                gitlabProblem = error.localizedDescription
            }
            isConnecting = false
        }
    }

    static func status(_ login: TelegramLogin, owns: Bool) -> String {
        switch login {
        case .ready(let name): "Signed in as \(name)."
        case .connecting: "Connecting…"
        case .scan, .password: "Finish signing in on a Telegram machine's page in this folder."
        case .paused: "Paused because capture or Telegram is switched off."
        case .failed(let why): why
        case .signedOut:
            owns
                ? "Not signed in yet. Open a Telegram machine in this folder and scan the code with the other phone. It uses the app keys you already entered."
                : "Shared with every folder that uses the shared login."
        }
    }
}
