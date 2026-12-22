import FritzUI
import SettingsUI
import SwiftUI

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
            } footer: {
                Text("Your selected model receives results from connected apps. Messages History includes message text and sender details from this Mac. Fritz asks before creating reminders or opening drafts in Mail or Messages. You decide when to send.")
                if let error = integrations.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }
        }
        .onDisappear { operation?.cancel() }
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
