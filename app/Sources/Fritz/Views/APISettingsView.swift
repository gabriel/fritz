import FormsUI
import Fritz
import FritzUI
import SettingsUI
import SwiftUI

struct APIEntry: Identifiable {
    enum Destination {
        case elevenLabs
        case search(PublicSearch)
        case settings(FritzSettingsTab)
        case model(AIProviderPreset)
    }

    let name: String
    let category: APICategory
    let keywords: String
    let destination: Destination
    var id: String { name }

    static let all: [APIEntry] = [
        APIEntry(name: "ElevenLabs", category: .audio, keywords: "text to speech TTS voices sound effects MP3",
                 destination: .elevenLabs),
        APIEntry(name: "Apple Calendar", category: .productivity, keywords: "schedule events", destination: .settings(.calendar)),
        APIEntry(name: "Apple Contacts", category: .productivity, keywords: "names addresses", destination: .settings(.integrations)),
        APIEntry(name: "Apple Mail", category: .productivity, keywords: "email drafts", destination: .settings(.integrations)),
        APIEntry(name: "Apple Reminders", category: .productivity, keywords: "tasks lists", destination: .settings(.integrations)),
        APIEntry(name: "Gmail", category: .productivity, keywords: "Google mail email", destination: .settings(.integrations)),
        APIEntry(name: "Google Drive", category: .productivity, keywords: "Docs Sheets Slides documents spreadsheets presentations",
                 destination: .settings(.integrations)),
        APIEntry(name: "Telegram", category: .messaging, keywords: "bot notifications", destination: .settings(.telegram)),
        APIEntry(name: "WhatsApp", category: .messaging, keywords: "groups notifications", destination: .settings(.whatsapp)),
    ] + PublicSearch.all.map {
        APIEntry(name: $0.name, category: $0.category, keywords: $0.topic, destination: .search($0))
    } + AIProviderPreset.allCases.filter { AIProviderCategory.remote.contains($0) }.map {
        APIEntry(name: $0.name, category: $0.category == .llm ? .chat : .decision,
                 keywords: "\($0.id) \($0.category.title) \($0.category == .llm ? "chat" : "judgments")", destination: .model($0))
    }

    struct Group: Identifiable {
        let id: APICategory
        let entries: [APIEntry]

        var includesSearch: Bool {
            entries.contains { entry in
                if case .search = entry.destination { return true }
                return false
            }
        }
    }

    static func groups(matching query: String) -> [Group] {
        let words = query.split { $0.isWhitespace || $0 == "-" }
        return APICategory.allCases.compactMap { category in
            let entries = all.filter { entry in
                let index = "\(entry.name) \(category.rawValue) \(entry.keywords)"
                return entry.category == category && words.allSatisfy { index.localizedStandardContains(String($0)) }
            }
            return entries.isEmpty ? nil : Group(id: category, entries: entries)
        }
    }
}

struct APIMenu: View {
    let state: FritzState
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Search APIs…") { show("") }
        Divider()
        ForEach(APIEntry.groups(matching: "")) { group in
            Menu(group.id.rawValue) {
                ForEach(group.entries) { entry in
                    Button(entry.name + "…") { show(entry.name) }
                }
            }
        }
    }

    private func show(_ query: String) {
        state.apiSearch = query
        state.selectSettings(.apis)
        openSettings()
    }
}

struct APISettingsView: View {
    @Bindable var state: FritzState
    @State private var editor: ModelsEditorSelection?
    @State private var error: String?
    @State private var audioError: String?
    @FocusState private var searching: Bool

    var body: some View {
        let groups = APIEntry.groups(matching: state.apiSearch)
        let count = groups.reduce(0) { $0 + $1.entries.count }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                FritzSearchField("Search APIs and categories", text: $state.apiSearch)
                    .focused($searching)
                Text(count == 1 ? "1 API" : "\(count) APIs")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            if let error { Text(error).foregroundStyle(.red).padding(.horizontal, 20) }
            if groups.contains(where: \.includesSearch) {
                Text("Fritz asks before sending a search to a service. Your chat model receives the results.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 20).padding(.top, 8)
            }
            if groups.isEmpty {
                ContentUnavailableView.search(text: state.apiSearch)
            } else {
                SettingsForm {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.entries) { entry in
                                row(entry)
                            }
                        } header: {
                            Text(group.id.rawValue)
                        } footer: {
                            if group.id == .audio {
                                if let message = audioError ?? state.integrations.elevenLabs.error {
                                    Text(message).foregroundStyle(.red).textSelection(.enabled)
                                }
                                if state.integrations.elevenLabs.voice == nil {
                                    Text("[ElevenLabs API key](https://elevenlabs.io/docs/api-reference/authentication) with voice access required.")
                                } else {
                                    Text("Generating an MP3 shares the approved text with ElevenLabs and uses credits.")
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear { searching = state.apiSearch.isEmpty }
        .onChange(of: state.apiSearch) { _, query in
            if query.isEmpty { searching = true }
        }
        .sheet(item: $editor) { selection in
            ModelsProviderEditor(store: state.providers, localModels: state.localModels,
                                 existing: selection.connection, initialPreset: selection.preset, remoteOnly: true)
        }
    }

    @ViewBuilder
    private func row(_ entry: APIEntry) -> some View {
        switch entry.destination {
        case .elevenLabs:
            ElevenLabsSettings(service: state.integrations.elevenLabs, feedback: $audioError)
        case .search(let api):
            FormToggle("\(entry.name)", subtitle: "\(api.topic)", isOn: Binding(
                get: { state.integrations.searches.contains(api.id.rawValue) },
                set: { enabled in
                    do {
                        try state.integrations.set(api, enabled: enabled)
                        error = nil
                    } catch { self.error = "Could not save access to \(api.name)." }
                }
            ))
        case .settings(let tab):
            LabeledContent(entry.name) {
                Button("Manage") { state.selectSettings(tab) }
                    .accessibilityLabel("Manage \(entry.name)")
            }
        case .model(let preset):
            let connections = state.providers.connections.filter {
                AIProviderPreset.matching(provider: $0.provider, baseURL: $0.baseURL) == preset
            }
            LabeledContent(entry.name) {
                if connections.count > 1 {
                    Menu("Edit") {
                        ForEach(connections) { connection in
                            Button(connection.name) { editor = ModelsEditorSelection(connection: connection) }
                        }
                    }.fixedSize()
                } else {
                    Button(connections.isEmpty ? "Set Up…" : "Edit…") {
                        editor = ModelsEditorSelection(connection: connections.first, preset: preset)
                    }
                }
            }
        }
    }
}

private struct ElevenLabsSettings: View {
    let service: ElevenLabs
    @State private var key = ""
    @State private var task: Task<Void, Never>?
    @Binding var feedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let voice = service.voice {
                FormToggle("ElevenLabs", subtitle: "Speech and sound effects", isOn: Binding(
                    get: { service.enabled }, set: { enabled in update { try service.set(enabled: enabled) } }
                ))
                HStack {
                    Picker("Voice", selection: Binding(
                        get: { voice.id }, set: { id in update { try service.select(id) } }
                    )) {
                        ForEach(service.voices) { Text($0.name).tag($0.id) }
                    }
                    Button("Refresh Voices") { load() }.disabled(task != nil)
                }
            } else if service.error == nil {
                FormRow("ElevenLabs", subtitle: "Speech and sound effects") {
                    HStack {
                        SecureField("API Key", text: $key)
                            .frame(maxWidth: 210)
                            .disabled(task != nil)
                        Button("Connect") { load() }
                            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || task != nil)
                    }
                }
            }
            if let task {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Loading voices…")
                    Button("Cancel") { task.cancel() }
                }
            } else if service.voice != nil || service.error != nil {
                Button("Disconnect ElevenLabs", role: .destructive) { update { try service.disconnect() } }
            }
        }
        .onDisappear { task?.cancel(); key = "" }
    }

    private func update(_ action: () throws -> Void) {
        do { try action(); feedback = nil }
        catch { feedback = error.localizedDescription }
    }

    private func load() {
        let entered = key
        key = ""
        feedback = nil
        task = Task {
            defer { task = nil }
            do { try await service.loadVoices(key: entered) }
            catch { if !Task.isCancelled { feedback = error.localizedDescription } }
        }
    }
}
