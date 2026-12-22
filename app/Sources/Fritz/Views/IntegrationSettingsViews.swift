import FritzUI
import SettingsUI
import SwiftUI
import UniformTypeIdentifiers

struct IntegrationApprovalView: View {
    let approval: IntegrationApproval
    var answer: ((String) -> Void)? = nil
    var usesGlass = false
    let resolve: (Bool) -> Void
    @State private var response = ""

    private var reply: String { response.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(approval.title).font(.headline).accessibilityAddTraits(.isHeader)
            if !approval.destination.isEmpty {
                Text(approval.destination).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            ViewThatFits(in: .vertical) {
                Text(approval.content).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                ScrollView { Text(approval.content).textSelection(.enabled) }.frame(height: 128)
            }
            .frame(maxHeight: 128, alignment: .topLeading)
            if approval.isQuestion {
                TextField("Your answer", text: $response, axis: .vertical).lineLimit(1...4)
            }
            HStack {
                Spacer()
                Button("Decline") { resolve(false) }
                Button(approval.action) {
                    if approval.isQuestion { answer?(reply) }
                    else { resolve(true) }
                }
                .buttonStyle(FritzButtonStyle(usesGlass ? .floatingPrimary : .primary))
                .disabled(approval.isQuestion && (reply.isEmpty || reply.utf8.count > 8_000))
            }
            .buttonStyle(FritzButtonStyle(usesGlass ? .floating : .content))
        }
        .padding(12)
        .background(ChatVisualStyle.pageBackground, in: RoundedRectangle(cornerRadius: ChatVisualStyle.composerCornerRadius))
        .overlay(RoundedRectangle(cornerRadius: ChatVisualStyle.composerCornerRadius).strokeBorder(.quaternary))
    }
}

struct PersonalIntegrationsSettingsView: View {
    let integrations: DesktopIntegrations
    @State private var operation: Task<Void, Never>?
    @State private var selected: Set<GoogleWorkspace.Service> = []
    @State private var choosingClient = false
    @State private var signIn: Task<Void, Never>?
    @State private var googleError: String?

    private var google: GoogleWorkspace { integrations.google }

    var body: some View {
        SettingsForm {
            Section {
                ForEach(DesktopIntegrations.Access.allCases) { access in
                    Toggle(access.title, isOn: Binding(
                        get: { integrations.isEnabled(access) },
                        set: { enabled in
                            operation = Task {
                                await integrations.set(access, enabled: enabled)
                                operation = nil
                            }
                        }
                    ))
                    .disabled(operation != nil)
                }
            } header: {
                Text("Apple")
            } footer: {
                Text("Your selected model receives results from connected apps. Messages History includes message text and sender details from this Mac. Fritz asks before creating reminders or opening drafts in Mail or Messages. You decide when to send.")
                if let error = integrations.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
            Section {
                if let email = google.email {
                    LabeledContent("Account") { Text(email).textSelection(.enabled) }
                }
                ForEach(GoogleWorkspace.Service.allCases) { service in
                    if google.error == nil && (google.email == nil || google.granted.contains(service)) {
                        Toggle(service.title, isOn: googleAccess(service))
                            .disabled(signIn != nil)
                    }
                }
                if google.email != nil || google.error != nil {
                    Button("Disconnect Google", role: .destructive) {
                        do {
                            try google.disconnect()
                            selected = []
                            googleError = nil
                        } catch { googleError = error.localizedDescription }
                    }
                } else if let signIn {
                    LabeledContent("Signing in…") {
                        Button("Cancel") { signIn.cancel() }
                    }
                } else {
                    Button("Connect Google…") { choosingClient = true }
                        .disabled(selected.isEmpty)
                }
            } header: {
                Text("Google")
            } footer: {
                if google.email == nil && google.error == nil {
                    Text("Select apps and choose your Google Cloud Desktop app OAuth client JSON file. [Setup guide](https://github.com/gabriel/fritz/blob/main/docs/connected-apps.md#google)")
                }
                Text("Access is read-only. Your selected model receives the results used in chat.")
                if let error = googleError ?? google.error {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                }
            }
        }
        .fileImporter(isPresented: $choosingClient, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                googleError = nil
                signIn = Task {
                    defer { signIn = nil }
                    do { try await google.connect(file: url, services: selected, open: NSWorkspace.shared.open) }
                    catch { if !Task.isCancelled { googleError = error.localizedDescription } }
                }
            case .failure:
                googleError = "Could not open the Google client file."
            }
        }
        .onDisappear {
            operation?.cancel()
            signIn?.cancel()
        }
    }

    private func googleAccess(_ service: GoogleWorkspace.Service) -> Binding<Bool> {
        Binding(
            get: { (google.email == nil ? selected : google.enabled).contains(service) },
            set: { enabled in
                googleError = nil
                if google.email != nil {
                    do { try google.set(service, enabled: enabled) }
                    catch { googleError = error.localizedDescription }
                } else if enabled {
                    selected.insert(service)
                } else {
                    selected.remove(service)
                }
            }
        )
    }
}

struct TelegramSettingsView: View {
    let channel: TelegramChannel
    @State private var token = ""
    @State private var feedback: String?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        SettingsForm {
            Section {
                if let name = channel.connectedName {
                    LabeledContent("Destination", value: name)
                    Toggle("Remote control", isOn: Binding(
                        get: { channel.remoteEnabled },
                        set: { enabled in perform { try channel.setRemoteEnabled(enabled) } }
                    ))
                    Button("Send Test Notification") {
                        perform {
                            guard let destination = try await channel.destination() else { return }
                            try await channel.send("This is a test notification from Fritz.", to: destination)
                            feedback = "Test notification sent."
                        }
                    }
                    Button("Disconnect Telegram", role: .destructive) { perform { try channel.disconnect() } }
                } else if let command = channel.pairingCommand, let bot = channel.pairingBot {
                    LabeledContent("Bot", value: "@\(bot)")
                    LabeledContent("Pairing Command") { Text(command).textSelection(.enabled) }
                    Button("Cancel Pairing") { operation?.cancel() }
                } else {
                    LabeledContent("Bot Token") {
                        SecureField("Bot Token", text: $token)
                            .labelsHidden()
                            .frame(maxWidth: 240)
                            .disabled(operation != nil)
                    }
                    Button("Connect Telegram") {
                        let entered = token
                        token = ""
                        perform { try await channel.connect(token: entered) }
                    }
                    .disabled(token.isEmpty || operation != nil)
                }
            } footer: {
                if channel.connected {
                    Text("Send /fritz followed by a message in the selected private chat. Fritz uses your default API-based model while the app is open.")
                } else if channel.pairingCommand != nil {
                    Text("Send the pairing command in a private Telegram chat with the bot.")
                } else {
                    Text("Enter a bot token from @BotFather to connect a dedicated Telegram bot.")
                }
                if let feedback { Text(feedback).textSelection(.enabled) }
                if let error = channel.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
        }
        .onDisappear { operation?.cancel(); token = "" }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        feedback = nil
        operation = Task {
            defer { operation = nil }
            do { try await action() }
            catch is CancellationError {}
            catch { if !Task.isCancelled { feedback = error.localizedDescription } }
        }
    }
}
