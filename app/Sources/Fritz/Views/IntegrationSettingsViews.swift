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

struct ConnectionFeedback: View {
    let issue: ConnectedAppIssue

    private var details: String {
        switch issue {
        case .denied(let pane):
            "Access denied. Allow Fritz in System Settings → Privacy & Security → \(pane)."
        case .failure(let message):
            message
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if case .denied = issue {
                Text(details).fixedSize()
                Text("Access denied. Allow Fritz in Privacy & Security.").fixedSize()
            }
            Text(details).lineLimit(1)
        }
        .font(.footnote)
        .foregroundStyle(.red)
        .textSelection(.enabled)
        .accessibilityLabel(details)
        .help(details)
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

    @State private var cloudflareToken = ""
    @State private var cloudflareAccount = ""
    @State private var cloudflareError: String?
    @State private var cloudflareOperation: Task<Void, Never>?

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
                        .settingsInfo("Your model receives results from connected apps. Fritz reads only selected calendars. Messages History shares text and sender details from this Mac. Fritz asks before creating reminders or opening drafts. You decide when to send.")
                    if let error = integrations.loadError {
                        ConnectionFeedback(issue: .failure(error))
                    }
                }
            }
            Section {
                if let email = google.email {
                    LabeledContent("Account") { Text(email).textSelection(.enabled) }
                } else if let error = google.error {
                    LabeledContent("Account") { ConnectionFeedback(issue: .failure(error)) }
                }
                ForEach(GoogleWorkspace.Service.allCases) { service in
                    if google.error == nil && (google.email == nil || google.granted.contains(service)) {
                        ConnectedAppRow(service.title, isOn: googleAccess(service),
                                        issue: serviceErrors[service].map(ConnectedAppIssue.failure))
                            .disabled(signIn != nil)
                    }
                }
            } header: {
                Text("Google")
                    .settingsInfo("Google access is read-only. Your selected model receives the results used in chat.")
            } footer: {
                HStack(spacing: 12) {
                    if let error = googleError {
                        ConnectionFeedback(issue: .failure(error))
                    } else if google.email == nil && google.error == nil {
                        Text("Select apps, then choose a desktop OAuth client JSON file. [Setup guide](https://github.com/gabriel/fritz/blob/main/docs/connected-apps.md#google)")
                    }
                    Spacer(minLength: 0)
                    googleAction
                        .fixedSize()
                        .font(.body)
                        .foregroundStyle(.primary)
                }
            }
            cloudflareSection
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
            cloudflareOperation?.cancel()
            cloudflareToken = ""
        }
    }

    private var cloudflareSection: some View {
        let sites = integrations.cloudflare
        return Section {
            if let subdomain = sites.subdomain {
                LabeledContent("Subdomain") { Text("\(subdomain).workers.dev").textSelection(.enabled) }
                ConnectedAppRow("Publish Sites", isOn: Binding(get: { sites.enabled }, set: { enabled in
                    performCloudflare { try sites.set(enabled: enabled) }
                }), issue: nil)
            } else if sites.loadError == nil {
                LabeledContent("Account ID") {
                    TextField("Cloudflare Account ID", text: $cloudflareAccount).labelsHidden().frame(maxWidth: 280)
                }
                LabeledContent("API Token") {
                    SecureField("Cloudflare API Token", text: $cloudflareToken).labelsHidden().frame(maxWidth: 280)
                }
            } else {
                LabeledContent("Connection") { FritzButton("Retry") { sites.start() } }
            }
        } header: {
            HStack {
                Text("Cloudflare")
                    .settingsInfo("Fritz stores your token in Keychain and asks before publishing a public static site. Disconnecting leaves published sites online.")
                if let issue = sites.loadError ?? cloudflareError { ConnectionFeedback(issue: .failure(issue)) }
            }
        } footer: {
            FritzFormActions {
                Text("[Setup guide](https://github.com/gabriel/fritz/blob/main/docs/connected-apps.md#cloudflare)")
                    .font(.footnote)
                Spacer(minLength: 0)
                if cloudflareOperation != nil {
                    ProgressView().controlSize(.small)
                } else if sites.subdomain != nil {
                    FritzButton("Disconnect Cloudflare", role: .destructive) {
                        performCloudflare { try sites.disconnect() }
                    }
                } else if sites.loadError == nil {
                    FritzButton("Connect Cloudflare", isPrimary: true) {
                        performCloudflare {
                            try await sites.connect(account: cloudflareAccount, token: cloudflareToken)
                            cloudflareToken = ""
                            cloudflareAccount = ""
                        }
                    }
                    .disabled(cloudflareAccount.isEmpty || cloudflareToken.isEmpty)
                }
            }
        }
        .disabled(cloudflareOperation != nil)
    }

    private func performCloudflare(_ action: @escaping @MainActor () async throws -> Void) {
        guard cloudflareOperation == nil else { return }
        cloudflareError = nil
        cloudflareOperation = Task {
            defer { cloudflareOperation = nil }
            do { try await action() }
            catch is CancellationError {}
            catch { if !Task.isCancelled { cloudflareError = error.localizedDescription } }
        }
    }

    private var googleAction: some View {
        HStack {
            if let signIn {
                ProgressView().controlSize(.small)
                Text("Signing in…")
                FritzButton("Cancel") { signIn.cancel() }
            } else if google.email != nil || google.error != nil {
                FritzButton("Disconnect Google", role: .destructive) {
                    do {
                        try google.disconnect()
                        selected = []
                        serviceErrors = [:]
                        googleError = nil
                    } catch { googleError = error.localizedDescription }
                }
            } else {
                FritzButton("Connect Google…", isPrimary: true) { choosingClient = true }
                    .disabled(selected.isEmpty)
            }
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
                } else if let command = channel.pairingCommand, let bot = channel.pairingBot {
                    LabeledContent("Bot", value: "@\(bot)")
                    LabeledContent("Pairing Command") { Text(command).textSelection(.enabled) }
                } else {
                    LabeledContent("Bot Token") {
                        SecureField("Bot Token", text: $token)
                            .labelsHidden()
                            .frame(maxWidth: 240)
                            .disabled(operation != nil)
                    }
                }
            } footer: {
                if channel.connected {
                    Text("Send /fritz followed by your message in the paired chat.")
                        .settingsInfo("While Fritz is open, your default API-based model replies in the paired private chat.")
                } else if channel.pairingCommand != nil {
                    Text("Send the pairing command to the bot in a private chat.")
                } else {
                    Text("Get a dedicated bot token from @BotFather.")
                }
                HStack {
                    if let error = channel.error {
                        ConnectionFeedback(issue: .failure(error))
                    } else if let feedback {
                        Text(feedback).font(.footnote).lineLimit(1).help(feedback)
                    }
                    Spacer(minLength: 0)
                    if channel.connectedName != nil {
                        FritzButton("Send Test Notification") {
                            perform {
                                guard let destination = try await channel.destinations().first else { return }
                                try await channel.send("This is a test notification from Fritz.", to: destination)
                                feedback = "Test notification sent."
                            }
                        }
                        .disabled(operation != nil)
                        FritzButton("Disconnect Telegram", role: .destructive) { perform { try channel.disconnect() } }
                            .disabled(operation != nil)
                    } else if channel.pairingCommand != nil && channel.pairingBot != nil {
                        FritzButton("Cancel Pairing") { operation?.cancel() }
                    } else {
                        FritzButton("Connect Telegram", isPrimary: true) {
                            let entered = token
                            token = ""
                            perform { try await channel.connect(token: entered) }
                        }
                        .disabled(token.isEmpty || operation != nil)
                    }
                }
                .font(.body)
                .foregroundStyle(.primary)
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

struct SlackSettingsView: View {
    let channel: SlackChannel
    @State private var token = ""
    @State private var channelID = ""
    @State private var feedback: String?
    @State private var error: String?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        SettingsForm {
            Section {
                if let destination = channel.destination {
                    LabeledContent("Destination") {
                        Text(destination.name).textSelection(.enabled)
                    }
                } else {
                    LabeledContent("Bot Token") {
                        SecureField("Bot Token", text: $token, prompt: Text("xoxb-…"))
                            .labelsHidden()
                            .frame(maxWidth: 240)
                    }
                    LabeledContent("Channel ID") {
                        TextField("Channel ID", text: $channelID, prompt: Text("C0123456789"))
                            .labelsHidden()
                            .frame(maxWidth: 240)
                    }
                }
            } header: {
                HStack {
                    Text("Connection")
                        .settingsInfo("Fritz stores your bot token in Keychain and asks before sending chat messages to this channel. It doesn’t read Slack history.")
                    Spacer(minLength: 0)
                    if let issue = channel.loadError ?? error {
                        ConnectionFeedback(issue: .failure(issue))
                    } else if let feedback {
                        Text(feedback).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                FritzFormActions {
                    Text("[Setup guide](https://github.com/gabriel/fritz/blob/main/docs/connected-apps.md#slack)")
                        .font(.footnote)
                    Spacer(minLength: 0)
                    if let destination = channel.destination {
                        FritzButton("Send Test Notification") {
                            perform {
                                try await channel.send("This is a test notification from Fritz.", to: destination)
                                feedback = "Test notification sent."
                            }
                        }
                        FritzButton("Disconnect Slack", role: .destructive) {
                            perform { try channel.disconnect() }
                        }
                    } else if channel.loadError != nil {
                        FritzButton("Retry") { channel.start() }
                    } else {
                        FritzButton("Connect Slack", isPrimary: true) {
                            let entered = token
                            let id = channelID
                            perform {
                                try await channel.connect(token: entered, channelID: id)
                                token = ""
                                channelID = ""
                            }
                        }
                        .disabled(token.isEmpty || channelID.isEmpty)
                    }
                }
            }
            .disabled(operation != nil)
        }
        .onDisappear { operation?.cancel(); token = "" }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        feedback = nil
        error = nil
        operation = Task {
            defer { operation = nil }
            do { try await action() }
            catch is CancellationError {}
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
