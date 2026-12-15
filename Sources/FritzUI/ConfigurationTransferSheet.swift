import AppKit
import Fritz
import SwiftUI

struct ProviderTextExport: Identifiable {
    let id = UUID()
    let text: String
    let includesKeys: Bool
    var format: ProviderConfigurationTransfer.Format = .curl

    var preview: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(minHeight: 130)
        .accessibilityLabel("Exported \(format.rawValue)")
        .privacySensitive(includesKeys)
    }

    struct CopyButton: View {
        let text: String
        @State private var copied = false

        var body: some View {
            Button(copied ? "Copied" : "Copy", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }
}

struct ProviderExportSheet: View {
    let store: ModelsStore
    let connection: ProviderConnection
    @Environment(\.dismiss) private var dismiss
    @State private var format = ProviderConfigurationTransfer.Format.curl
    @State private var includeKey = false
    @State private var exported: ProviderTextExport?
    @State private var error: String?

    var body: some View {
        FritzDialog("Export \(connection.name)") {
            Form {
                Section {
                    Picker("Format", selection: $format) {
                        ForEach(ProviderConfigurationTransfer.Format.allCases, id: \.self) { format in
                            Text(format.rawValue).tag(format)
                        }
                    }
                    Toggle("Include API Key", isOn: $includeKey).toggleStyle(.checkbox)
                } footer: {
                    if let error {
                        Text(error).foregroundStyle(.red).textSelection(.enabled)
                    } else if includeKey {
                        Text("The API key is visible in the preview and copied text.")
                    }
                }
                if let exported {
                    Section { exported.preview.id(exported.id) }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, 0, for: .scrollContent)
        } actions: {
            if let exported {
                ProviderTextExport.CopyButton(text: exported.text).id(exported.id)
            }
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(.vertical, 12)
        .frame(width: 600, height: 460)
        .onChange(of: format, initial: true) { updatePreview() }
        .onChange(of: includeKey) { updatePreview() }
    }

    private func updatePreview() {
        do {
            let text = try store.exportProvider(connection, format: format, includeKey: includeKey)
            exported = ProviderTextExport(text: text, includesKeys: includeKey, format: format)
            error = nil
        } catch {
            exported = nil
            self.error = error.localizedDescription
        }
    }
}

struct ConfigurationTransferSheet<Store: ModelsProviderStore>: View {
    let store: Store
    var exported: ProviderTextExport?
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var overwritesExisting = true
    @State private var error: String?
    @State private var isImporting = false
    @State private var importTask: Task<Void, Never>?

    var body: some View {
        FritzDialog(exported == nil ? "Import Models" : "Export Models") {
            Form {
                Section {
                    if let exported {
                        exported.preview
                    } else {
                        TextEditor(text: $text)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 180)
                            .accessibilityLabel("Provider configuration to import").privacySensitive()
                            .disabled(isImporting)
                            .onChange(of: text) { error = nil }
                    }
                } footer: {
                    Text(guidance)
                    if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                }
                if exported == nil {
                    Section {
                        Toggle("Overwrite existing", isOn: $overwritesExisting)
                            .toggleStyle(.checkbox).disabled(isImporting)
                    } footer: {
                        Text("Matches the service name. Overwrite keeps saved keys when no key is included and the endpoint is unchanged.")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, 0, for: .scrollContent)
        } actions: {
            if isImporting {
                ProgressView().controlSize(.small).accessibilityLabel("Importing models")
            }
            transferAction
            Spacer()
            Button(exported == nil ? "Cancel" : "Done") { dismiss() }
                .keyboardShortcut(.cancelAction).disabled(isImporting)
            if exported == nil {
                Button("Import", action: importProviders).keyboardShortcut(.defaultAction)
                    .disabled(isImporting || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.vertical, 12)
        .frame(width: 600, height: exported == nil ? 480 : 350)
        .interactiveDismissDisabled(isImporting)
        .onDisappear { importTask?.cancel() }
    }

    @ViewBuilder private var transferAction: some View {
        if let exported {
            ProviderTextExport.CopyButton(text: exported.text)
        } else {
            Button("Paste", systemImage: "doc.on.clipboard") {
                guard let value = NSPasteboard.general.string(forType: .string), !value.isEmpty else {
                    error = "Copy a provider configuration first."
                    return
                }
                guard value.utf8.count <= ProviderConfigurationTransfer.maximumBytes else {
                    error = "The configuration must be no larger than 1 MB."
                    return
                }
                text = value; error = nil
            }.disabled(isImporting)
        }
    }

    private var guidance: String {
        guard let exported else {
            let format = ProviderConfigurationTransfer.Format.detect(in: text)
            let prompt = format.map { "\($0.rawValue) detected." } ?? "Paste a provider configuration in cURL, JSON, or plain text."
            return "\(prompt) Included API keys are saved in Keychain. Providers without keys can be completed later."
        }
        return exported.includesKeys
            ? "This export includes API keys. Share it only with people who should have access."
            : "Checks the provider’s model list. Required API keys are replaced with YOUR_API_KEY."
    }

    private func importProviders() {
        isImporting = true; error = nil
        importTask = Task {
            defer { isImporting = false; importTask = nil }
            do {
                try await store.importProviders(text, policy: overwritesExisting ? .overwrite : .skip)
                try Task.checkCancellation()
                text = ""; dismiss()
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
    }
}
