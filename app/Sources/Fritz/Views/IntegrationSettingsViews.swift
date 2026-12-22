import FritzUI
import SettingsUI
import SwiftUI
import UniformTypeIdentifiers

struct IntegrationApprovalView: View {
    let approval: IntegrationApproval
    var answer: ((String) -> Void)? = nil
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
                FritzButton("Decline") { resolve(false) }
                FritzButton(isPrimary: true) {
                    if approval.isQuestion { answer?(reply) }
                    else { resolve(true) }
                } label: {
                    Text(approval.action)
                }
                .disabled(approval.isQuestion && (reply.isEmpty || reply.utf8.count > 8_000))
            }
        }
        .padding(12)
        .background(ChatVisualStyle.pageBackground, in: RoundedRectangle(cornerRadius: ChatVisualStyle.composerCornerRadius))
        .overlay(RoundedRectangle(cornerRadius: ChatVisualStyle.composerCornerRadius).strokeBorder(.quaternary))
    }
}

private struct ConnectionFeedback: View {
    let issue: ConnectedAppIssue
    @State private var showingDetails = false

    private var details: String {
        switch issue {
        case .denied(let pane):
            "Access denied. Allow Fritz in System Settings → Privacy & Security → \(pane)."
        case .failure(let message):
            message
        }
    }

    var body: some View {
        Button {
            showingDetails = true
        } label: {
            HStack(spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    if case .denied = issue {
                        Text(details).fixedSize()
                        Text("Access denied. Allow Fritz in Privacy & Security.").fixedSize()
                    }
                    Text(details).lineLimit(1)
                }
                Image(systemName: "info.circle")
            }
            .font(.footnote)
            .foregroundStyle(.red)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(details)
        .help(details)
        .popover(isPresented: $showingDetails) {
            Text(details)
                .textSelection(.enabled)
                .frame(width: 280, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding()
        }
    }
}

struct ConnectedAppRow<Accessory: View>: View {
    let title: String
    @Binding var isOn: Bool
    let issue: ConnectedAppIssue?
    let accessory: Accessory

    init(_ title: String, isOn: Binding<Bool>, issue: ConnectedAppIssue?,
         @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.title = title
        _isOn = isOn
        self.issue = issue
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title).fixedSize().accessibilityHidden(true)
            Spacer(minLength: 0)
            if let issue { ConnectionFeedback(issue: issue) }
            accessory
            Toggle(title, isOn: $isOn).labelsHidden().fixedSize()
        }
    }
}

struct PersonalIntegrationsSettingsView: View {
    let integrations: DesktopIntegrations
    let calendar: CalendarAccess
    @Environment(\.scenePhase) private var phase
    @State private var operation: Task<Void, Never>?
    @State private var selected: Set<GoogleWorkspace.Service> = []
    @State private var choosingClient = false
    @State private var signIn: Task<Void, Never>?
    @State private var googleError: String?
    @State private var serviceErrors: [GoogleWorkspace.Service: String] = [:]

    private var google: GoogleWorkspace { integrations.google }

    var body: some View {
        SettingsForm {
            Section {
                ConnectedAppRow("Calendar", isOn: calendarAccess, issue: calendar.issue) {
                    if calendar.connected && calendar.authorized && !calendar.isConnecting {
                        CalendarSelectionMenu(calendar: calendar)
                    }
                }
                .disabled(operation != nil || calendar.isConnecting)
                ForEach(DesktopIntegrations.Access.allCases) { access in
                    ConnectedAppRow(access.title, isOn: appleAccess(access), issue: integrations.issues[access])
                        .disabled(operation != nil)
                }
            } header: {
                HStack {
                    Text("Apple")
                    if let error = integrations.loadError {
                        ConnectionFeedback(issue: .failure(error))
                    }
                }
            } footer: {
                Text("Your selected model receives results from connected apps. Fritz reads events only from calendars you select. Messages History includes message text and sender details from this Mac. Fritz asks before creating reminders or opening drafts in Mail or Messages. You decide when to send.")
            }
            Section {
                if let email = google.email {
                    LabeledContent("Account") { Text(email).textSelection(.enabled) }
                }
                ForEach(GoogleWorkspace.Service.allCases) { service in
                    if google.error == nil && (google.email == nil || google.granted.contains(service)) {
                        ConnectedAppRow(service.title, isOn: googleAccess(service),
                                        issue: serviceErrors[service].map(ConnectedAppIssue.failure))
                            .disabled(signIn != nil)
                    }
                }
                HStack {
                    if google.email != nil || google.error != nil {
                        Button("Disconnect Google", role: .destructive) {
                            do {
                                try google.disconnect()
                                selected = []
                                serviceErrors = [:]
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
                    if let error = googleError ?? google.error {
                        Spacer()
                        ConnectionFeedback(issue: .failure(error))
                    }
                }
            } header: {
                Text("Google")
            } footer: {
                if google.email == nil && google.error == nil {
                    Text("Select apps and choose your Google Cloud Desktop app OAuth client JSON file. [Setup guide](https://github.com/gabriel/fritz/blob/main/docs/connected-apps.md#google)")
                }
                Text("Access is read-only. Your selected model receives the results used in chat.")
            }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            integrations.refreshPermissions()
            await calendar.refresh()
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

    private var calendarAccess: Binding<Bool> {
        Binding(
            get: { calendar.connected },
            set: { enabled in
                if enabled {
                    operation = Task {
                        defer { operation = nil }
                        await calendar.connect()
                    }
                } else {
                    calendar.disconnect()
                }
            }
        )
    }

    private func appleAccess(_ access: DesktopIntegrations.Access) -> Binding<Bool> {
        Binding(
            get: { integrations.isEnabled(access) },
            set: { enabled in
                operation = Task {
                    defer { operation = nil }
                    await integrations.set(access, enabled: enabled)
                }
            }
        )
    }

    private func googleAccess(_ service: GoogleWorkspace.Service) -> Binding<Bool> {
        Binding(
            get: { (google.email == nil ? selected : google.enabled).contains(service) },
            set: { enabled in
                googleError = nil
                serviceErrors[service] = nil
                if google.email != nil {
                    do { try google.set(service, enabled: enabled) }
                    catch { serviceErrors[service] = error.localizedDescription }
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
                            guard let destination = try await channel.destinations().first else { return }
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
