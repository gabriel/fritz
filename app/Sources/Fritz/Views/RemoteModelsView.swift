import FormsUI
import FritzUI
import SwiftUI

struct RemoteModelsView: View {
    let state: FritzState
    @State private var editor: ToolModel?

    private var providers: [RemoteToolProvider] {
        let audio = state.integrations.elevenLabs
        let keys = state.integrations.apiConnections
        let models = [ToolModel.elevenLabs(audio)] + KeyedAPI.all.map { ToolModel.keyed($0, keys) }
        return models.map { model in
            let status: String
            if model.loadError != nil { status = "Needs Setup" }
            else if !model.connected { status = "Setup Required" }
            else { status = model.enabled ? "Configured" : "Paused" }
            return RemoteToolProvider(id: model.id, name: model.name, models: model.summary,
                                      capabilities: model.capabilities, status: status) {
                editor = model
            }
        }
    }

    var body: some View {
        ModelsCatalogView(store: state.providers, runtime: state.localModels, location: .remote,
                          toolProviders: providers)
            .sheet(item: $editor) { model in ToolModelEditor(model: model) }
    }
}

private enum ToolModel: Identifiable {
    case elevenLabs(ElevenLabs)
    case keyed(KeyedAPI, APIConnections)

    var id: String {
        switch self {
        case .elevenLabs: "elevenlabs"
        case .keyed(let api, _): api.id
        }
    }

    var name: String {
        switch self {
        case .elevenLabs: "ElevenLabs"
        case .keyed(let api, _): api.name
        }
    }

    var summary: String {
        switch self {
        case .elevenLabs: "Text to speech · Multilingual v2 and sound effects"
        case .keyed(let api, _): api.topic
        }
    }

    var capabilities: [String] {
        switch self {
        case .elevenLabs: ["Audio", "Text to Speech", "Sound Effects"]
        case .keyed(let api, _):
            switch api.output {
            case .speech: ["Audio", "Text to Speech"]
            case .translation: ["Translation"]
            case .detection: ["Language Detection"]
            }
        }
    }

    var documentation: String {
        switch self {
        case .elevenLabs: "https://elevenlabs.io/docs/api-reference/authentication"
        case .keyed(let api, _): api.documentation
        }
    }

    @MainActor var connected: Bool {
        switch self {
        case .elevenLabs(let audio): audio.voice != nil
        case .keyed(let api, let keys): keys.saved.contains(api.id)
        }
    }

    @MainActor var enabled: Bool {
        switch self {
        case .elevenLabs(let audio): audio.enabled
        case .keyed(let api, let keys): keys.grants[api.id] != nil
        }
    }

    @MainActor var loadError: String? {
        switch self {
        case .elevenLabs(let audio): audio.error
        case .keyed(_, let keys): keys.error
        }
    }
}

private struct ToolModelEditor: View {
    let model: ToolModel
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var error: String?
    @State private var removing = false
    @State private var loading: Task<Void, Never>?

    private var canRemove: Bool {
        if case .elevenLabs(let audio) = model, audio.error != nil { return true }
        return model.connected
    }

    private var hasKey: Bool { !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                GroupedForm {
                    Section {
                        if model.connected {
                            FormToggle("Enable in Chat", isOn: Binding(get: { model.enabled }, set: setEnabled))
                        }
                        if case .elevenLabs(let audio) = model, let voice = audio.voice {
                            FormRow("Voice") {
                                Picker("Voice", selection: Binding(
                                    get: { voice.id },
                                    set: { id in update { try audio.select(id) } }
                                )) {
                                    ForEach(audio.voices) { Text($0.name).tag($0.id) }
                                }
                                .labelsHidden()
                            }
                        } else if let error = model.loadError {
                            LabeledContent("Keychain") { ConnectionFeedback(appName: "Fritz", issue: .failure(error)) }
                        } else {
                            FormRow(model.connected ? "Replacement Key" : "API Key") {
                                SecureField("API Key", text: $key).frame(maxWidth: 260)
                            }
                        }
                    } header: {
                        Text(model.summary).settingsInfo(providerInfo)
                    } footer: {
                        if case .elevenLabs = model, !model.connected {
                            Text("Use a key with voice access.")
                        }
                        if let url = URL(string: model.documentation) {
                            Link("API Documentation", destination: url).buttonStyle(.link)
                        }
                    }
                }
                .disabled(loading != nil)
                actions
                    .padding([.horizontal, .bottom], 20)
            }
            .navigationTitle(model.name)
        }
        .frame(width: 540, height: 320)
        .confirmationDialog("Remove the \(model.name) key from Fritz?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove Key", role: .destructive) {
                update {
                    switch model {
                    case .elevenLabs(let audio): try audio.disconnect()
                    case .keyed(let api, let keys): try keys.remove(api)
                    }
                    dismiss()
                }
            }
        }
        .onDisappear { loading?.cancel(); key = "" }
    }

    private var providerInfo: String {
        switch model {
        case .elevenLabs:
            "Generating an MP3 sends approved text to ElevenLabs and uses credits."
        case .keyed:
            "Fritz stores your key in Keychain. The provider checks it on the first approved request and may charge for usage."
        }
    }

    private var actions: some View {
        HStack {
            if let loading {
                ProgressView().controlSize(.small)
                Text("Loading voices…")
                Spacer()
                FritzButton("Cancel") { loading.cancel() }.keyboardShortcut(.cancelAction)
            } else {
                if canRemove {
                    FritzButton("Remove Key…") { removing = true }
                }
                if case .elevenLabs = model, model.connected {
                    FritzButton("Refresh Voices") { loadVoices() }
                }
                if let message = error {
                    ConnectionFeedback(appName: "Fritz", issue: .failure(message))
                }
                Spacer()
                if (model.connected && !hasKey) || model.loadError != nil {
                    FritzButton("Done", isPrimary: true) { dismiss() }
                        .keyboardShortcut(.defaultAction)
                        .onExitCommand { dismiss() }
                } else {
                    FritzButton("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    FritzButton(isPrimary: true) {
                        switch model {
                        case .elevenLabs: loadVoices()
                        case .keyed(let api, let keys):
                            update {
                                try keys.save(api, key: key, enabled: !model.connected || model.enabled)
                                dismiss()
                            }
                        }
                    } label: {
                        Text(model.connected ? "Replace Key" : "Save and Enable")
                    }
                    .disabled(!hasKey)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func setEnabled(_ enabled: Bool) {
        update {
            switch model {
            case .elevenLabs(let audio): try audio.set(enabled: enabled)
            case .keyed(let api, let keys): try keys.save(api, key: "", enabled: enabled)
            }
        }
    }

    private func update(_ action: () throws -> Void) {
        do { try action(); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func loadVoices() {
        guard case .elevenLabs(let audio) = model, loading == nil else { return }
        let entered = key
        key = ""
        error = nil
        loading = Task {
            defer { loading = nil }
            do { try await audio.loadVoices(key: entered) }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
