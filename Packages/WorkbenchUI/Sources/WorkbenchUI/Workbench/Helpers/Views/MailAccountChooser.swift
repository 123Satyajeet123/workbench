import MailReader
import SwiftUI

struct MailAccountChooser: View {
    let model: HelperModel
    let source: IMAPSource
    @State private var email = ""
    @State private var host = ""
    @State private var port = 993
    @State private var username = ""
    @State private var password = ""
    @State private var ticked: Set<String> = []
    @State private var isConnecting = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text(
                "\(model.name) reads mail over IMAP from any provider, such as Murena, Fastmail, Zoho, iCloud or Gmail. It only reads: mail stays unread, and nothing is moved, deleted or sent."
            )
            .foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
            if source.available.isEmpty { form } else { boxes }
            if let problem {
                Text(problem).foregroundStyle(Tone.bad.color).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear(perform: fill)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            TextField("Email address", text: $email, prompt: Text("you@murena.io")).textContentType(.emailAddress)
            HStack {
                TextField("IMAP server", text: $host, prompt: Text(serverGuess))
                TextField("Port", value: $port, format: .number.grouping(.never)).frame(width: 70)
            }
            TextField("Username", text: $username, prompt: Text(email.isEmpty ? "Usually your email address" : email))
            SecureField("App password", text: $password, prompt: Text("App password"))
            Text(
                "Make an app password in your provider's security settings, then use it here. It is kept in your Mac's Keychain."
            )
            .textStyle(.callout).foregroundStyle(.supporting).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(isConnecting ? "Connecting…" : "Connect", action: connect)
                    .buttonStyle(.primary).disabled(isConnecting || email.isEmpty || password.isEmpty)
                if isConnecting { ProgressView().controlSize(.small) }
                if source.isChanging, source.isReady { Button("Keep reading as before", action: source.keep) }
            }
        }
        .textFieldStyle(.roundedBorder)
        .frame(maxWidth: 460, alignment: .leading)
    }

    private var boxes: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Choose the mailboxes to read").textStyle(.headline)
            ForEach(source.available) { box in
                Toggle(
                    box.title,
                    isOn: Binding(
                        get: { ticked.contains(box.name) },
                        set: { on in if on { ticked.insert(box.name) } else { ticked.remove(box.name) } })
                )
                .toggleStyle(.checkbox)
            }
            HStack {
                Button("Read \(ticked.count == 1 ? "this mailbox" : "these \(ticked.count) mailboxes")") {
                    model.attempt("save the mailboxes") {
                        try source.choose(source.available.filter { ticked.contains($0.name) })
                    }
                    model.reload()
                }
                .buttonStyle(.primary).disabled(ticked.isEmpty)
                if source.isReady { Button("Cancel", action: source.keep) }
            }
        }
    }

    private var serverGuess: String {
        email.split(separator: "@").last.map { "imap.\($0)" } ?? "imap.example.com"
    }

    private func fill() {
        if let account = source.account {
            email = account.email
            host = account.host
            port = account.port
            username = account.username == account.email ? "" : account.username
        }
        ticked = Set(source.mailboxes.isEmpty ? ["INBOX"] : source.mailboxes.map(\.name))
    }

    private func connect() {
        isConnecting = true
        problem = nil
        let server = host.isEmpty ? serverGuess : host
        Task {
            do {
                try await source.connect(email: email, host: server, port: port, username: username, password: password)
                password = ""
                if ticked.isEmpty || !source.available.contains(where: { ticked.contains($0.name) }) {
                    ticked = Set(source.available.filter { $0.name.uppercased() == "INBOX" }.map(\.name))
                }
            } catch {
                problem = error.localizedDescription
            }
            isConnecting = false
        }
    }
}
