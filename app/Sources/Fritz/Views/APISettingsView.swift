import FormsUI
import Fritz
import FritzUI
import SettingsUI
import SwiftUI

struct APIEntry: Identifiable {
    enum Destination {
        case elevenLabs
        case keyed(KeyedAPI)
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
        APIEntry(name: "ElevenLabs", category: .audio, keywords: "text to speech TTS voices sound effects MP3 API key",
                 destination: .elevenLabs),
        APIEntry(name: "Apple Calendar", category: .productivity, keywords: "schedule events", destination: .settings(.integrations)),
        APIEntry(name: "Apple Contacts", category: .productivity, keywords: "names addresses", destination: .settings(.integrations)),
        APIEntry(name: "Apple Mail", category: .productivity, keywords: "email drafts", destination: .settings(.integrations)),
        APIEntry(name: "Apple Reminders", category: .productivity, keywords: "tasks lists", destination: .settings(.integrations)),
        APIEntry(name: "Gmail", category: .productivity, keywords: "Google mail email", destination: .settings(.integrations)),
        APIEntry(name: "Google Drive", category: .productivity, keywords: "Docs Sheets Slides documents spreadsheets presentations",
                 destination: .settings(.integrations)),
        APIEntry(name: "Apple Messages", category: .messaging, keywords: "iMessage history drafts", destination: .settings(.integrations)),
        APIEntry(name: "Telegram", category: .messaging, keywords: "bot notifications", destination: .settings(.telegram)),
        APIEntry(name: "WhatsApp", category: .messaging, keywords: "groups notifications", destination: .settings(.whatsapp)),
    ] + KeyedAPI.all.map {
        let aliases = $0.tool == .apiSpeech ? "TTS MP3" : $0.tool == .apiTranslate ? "translate" : "lookup"
        return APIEntry(name: $0.name, category: $0.category, keywords: "\($0.topic) \(aliases) API key token",
                        destination: .keyed($0))
    } + PublicSearch.all.map {
        APIEntry(name: $0.name, category: $0.category, keywords: $0.topic, destination: .search($0))
    } + AIProviderPreset.allCases.filter { AIProviderCategory.remote.contains($0) }.map {
        APIEntry(name: $0.name, category: $0.category == .llm ? .chat : .decision,
                 keywords: "\($0.id) \($0.category.title) \($0.category == .llm ? "chat" : "judgments")", destination: .model($0))
    }

    struct Group: Identifiable {
        let id: APICategory
        let entries: [APIEntry]

        var includesElevenLabs: Bool {
            entries.contains { entry in
                if case .elevenLabs = entry.destination { return true }
                return false
            }
        }

        var includesSearch: Bool {
            entries.contains { entry in
                switch entry.destination {
                case .keyed, .search: true
                default: false
                }
            }
        }
    }

    enum Filter: String, CaseIterable {
        case all = "All APIs"
        case keys = "Service Keys"
        case saved = "Saved Service Keys"
    }

    static func groups(matching query: String, filter: Filter = .all, saved: Set<String> = []) -> [Group] {
        let words = query.split { $0.isWhitespace || $0 == "-" }
        return APICategory.allCases.compactMap { category in
            let entries = all.filter { entry in
                guard entry.category == category else { return false }
                if filter != .all {
                    let id: String
                    switch entry.destination {
                    case .elevenLabs: id = "elevenlabs"
                    case .keyed(let api): id = api.id
                    default: return false
                    }
                    if filter == .saved && !saved.contains(id) { return false }
                }
                let index = "\(entry.name) \(category.rawValue) \(entry.keywords)"
                return words.allSatisfy { index.localizedStandardContains(String($0)) }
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
        state.apiFilter = .all
        state.apiSearch = query
        state.selectSettings(.apis)
        openSettings()
    }
}

struct APISettingsView: View {
    @Bindable var state: FritzState
    @State private var keyEditor: KeyedAPI?
    @State private var editor: ModelsEditorSelection?
    @State private var error: String?
    @State private var audioError: String?
    @FocusState private var searching: Bool

    var body: some View {
        let connections = state.integrations.apiConnections
        let keys = connections.saved.union(state.integrations.elevenLabs.voice == nil ? [] : ["elevenlabs"])
        let groups = APIEntry.groups(matching: state.apiSearch, filter: state.apiFilter, saved: keys)
        let count = groups.reduce(0) { $0 + $1.entries.count }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                FormSearchField("Search APIs and categories", text: $state.apiSearch)
                    .focused($searching)
                Picker("Filter APIs", selection: $state.apiFilter) {
                    ForEach(APIEntry.Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().fixedSize()
                Text(count == 1 ? "1 API" : "\(count) APIs")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            if let message = connections.error ?? error {
                Text(message).foregroundStyle(.red).padding(.horizontal, 20)
            }
            if groups.contains(where: \.includesSearch) {
                Text("Fritz asks before sharing a request. API usage may cost credits. Your chat model receives the results.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 20).padding(.top, 8)
            }
            if groups.isEmpty && state.apiFilter == .saved && keys.isEmpty {
                ContentUnavailableView("No Saved Service Keys", systemImage: "key")
            } else if groups.isEmpty {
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
                            if group.includesElevenLabs {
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
        .sheet(item: $keyEditor) { api in
            APIKeyEditor(service: api, connections: connections)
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
        case .keyed(let api):
            let connections = state.integrations.apiConnections
            let saved = connections.saved.contains(api.id)
            FormRow("\(api.name)", subtitle: "\(api.topic)") {
                HStack(spacing: 10) {
                    if saved {
                        Toggle("Enable \(api.name) in Chat", isOn: Binding(
                            get: { connections.grants[api.id] != nil },
                            set: { enabled in
                                do {
                                    try connections.save(api, key: "", enabled: enabled)
                                    error = nil
                                } catch { self.error = error.localizedDescription }
                            }
                        )).labelsHidden().controlSize(.small)
                    }
                    Button(saved ? "Manage…" : "Add Key…") { keyEditor = api }
                        .accessibilityLabel(saved ? "Manage \(api.name)" : "Add \(api.name) Key")
                }
            }
            .disabled(connections.error != nil)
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

private struct APIKeyEditor: View {
    let service: KeyedAPI
    let connections: APIConnections
    @State private var key = ""
    @State private var error: String?
    @State private var removing = false
    @Environment(\.dismiss) private var dismiss

    private var saved: Bool { connections.saved.contains(service.id) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                GroupedForm {
                    Section {
                        FormRow(saved ? "Replacement Key" : "API Key") {
                            SecureField("Key or access token", text: $key)
                                .frame(maxWidth: 260)
                        }
                        if let url = URL(string: service.documentation) {
                            Link("API Documentation", destination: url)
                        }
                    } header: {
                        Text(service.topic)
                    } footer: {
                        Text("Keys stay in Keychain until an approved request. The service checks the key on first use. Requests may use paid credits.")
                        if service.category == .workspace {
                            Text("Use read-only access. Your chat model receives matching records.")
                        }
                        if let error { Text(error).foregroundStyle(.red) }
                    }
                }
                HStack {
                    if saved {
                        FritzButton("Remove Key…") { removing = true }
                    }
                    Spacer()
                    FritzButton("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    FritzButton(isPrimary: true) {
                        do {
                            try connections.save(service, key: key, enabled: !saved || connections.grants[service.id] != nil)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    } label: {
                        Text(saved ? "Replace Key" : "Save and Enable")
                    }
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
                .padding([.horizontal, .bottom], 20)
            }
            .navigationTitle(service.name)
        }
        .frame(width: 500, height: 300)
        .confirmationDialog("Remove the \(service.name) key from Fritz?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove Key", role: .destructive) {
                do { try connections.remove(service); dismiss() }
                catch { self.error = error.localizedDescription }
            }
        }
        .onDisappear { key = "" }
    }
}
