import Fritz
import FritzUI
import SwiftUI
import ToastUI

struct DecisionModelInventory: Decodable {
    struct Model: Decodable, Identifiable {
        let id: String
        let name: String
        let modelId: String
        let modelName: String?

        var displayName: String {
            modelName.map { "\($0) · \(name)" } ?? name
        }

        var shortName: String {
            ModelGuidance.decisionShortName(modelID: modelId) ?? modelName ?? name
        }

        var pickerItem: ModelPickerItem<String> {
            let isLocal = id.hasPrefix("local:")
            let provider = isLocal ? PickerProvider(.ollaya)
                : PickerProvider(id: "remote-decision", displayName: "Remote Decision Models", groupID: "remote-decision")
            return .init(id: id, value: id, displayName: displayName,
                         modelID: modelId, provider: provider, shortName: shortName, isInstalled: isLocal)
        }
    }

    let models: [Model]
    let automaticModelId: String?
    let installGuidance: String

    var automatic: ModelPickerItem<String> {
        let id = AppSettings.automaticDecisionModel
        return .init(id: id, value: id, displayName: "Automatic", modelID: id, provider: .init(.ollaya))
    }

    func selectedModel(for preference: String) -> Model? {
        let id = preference == AppSettings.automaticDecisionModel ? automaticModelId : preference
        return models.first { $0.id == id }
    }

    func buttonTitle(for preference: String) -> String {
        selectedModel(for: preference)?.shortName
            ?? (preference == AppSettings.automaticDecisionModel ? "Decision" : "Unavailable")
    }
}

/// Keep the decision label current even while the popover is closed or showing LLMs.
struct DecisionModelReader<Content: View>: View {
    let placement: DecisionModelPicker.Placement
    @ViewBuilder let content: (DecisionModelPicker) -> Content
    @Environment(FritzState.self) private var state
    @Environment(\.appearsActive) private var appearsActive
    @State private var inventory: DecisionModelInventory?
    @State private var error: String?
    @State private var refresh = UUID()

    private var runningDecisionModel: String? {
        // Stop retains the session until the agent confirms that the worker has exited.
        NativeModelDescriptor.decisionCatalog.first { model in
            let status = state.localModels.sessions[model.id]?.status
            return status == .running || status == .stopping
        }?.id
    }

    var body: some View {
        content(DecisionModelPicker(placement: placement, state: state, inventory: inventory, error: error,
                                    refresh: { refresh = UUID() }))
            .onChange(of: appearsActive) { if appearsActive { refresh = UUID() } }
            .onChange(of: runningDecisionModel) { refresh = UUID() }
            .onChange(of: state.providers.modelDownloads.completedDownloads) { refresh = UUID() }
            .onChange(of: state.providers.connections) { refresh = UUID() }
            .onChange(of: state.agent.isRunning) { refresh = UUID() }
            .task(id: refresh) {
                do {
                    let result: DecisionModelInventory = try await state.agent.request("decisions.models")
                    try Task.checkCancellation()
                    inventory = result
                    error = nil
                } catch is CancellationError {
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = error.localizedDescription
                }
            }
    }
}

struct DecisionModelPicker: View {
    enum Placement { case composer, settings(Binding<ChatModelOption?>) }
    let placement: Placement
    let state: FritzState
    let inventory: DecisionModelInventory?
    let error: String?
    let refresh: () -> Void
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    private var selection: String { state.settings.decisionModel }

    var title: String {
        if error != nil { return "Unavailable" }
        return inventory?.buttonTitle(for: selection) ?? "Loading…"
    }

    var summary: String {
        guard error == nil, let inventory else { return title }
        let automatic = selection == AppSettings.automaticDecisionModel
        guard let model = inventory.selectedModel(for: selection) else {
            return automatic ? "No decision model available" : "Unavailable model"
        }
        return automatic ? "Automatic · \(model.displayName)" : model.displayName
    }

    @ViewBuilder var body: some View {
        if let error {
            ContentUnavailableView {
                Label("Decision Models Unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Retry", action: refresh)
            }
        } else if let inventory {
            switch placement {
            case .settings(let setup):
                @Bindable var settings = state.settings
                FritzDecisionSettingsView(settings: settings, inventory: inventory, setup: setup, openModels: openModels)
                    .sheet(item: setup, onDismiss: refresh) { model in
                        ModelsProviderEditor(store: state.providers, localModels: state.localModels,
                                             existing: state.providers.setupConnection(for: model), initialModel: model,
                                             decisionSelection: $settings.decisionModel)
                    }
            case .composer:
                picker(inventory)
            }
        } else {
            ProgressView("Loading Decision Models")
        }
    }

    private func picker(_ inventory: DecisionModelInventory) -> some View {
        VStack(spacing: 0) {
            ModelPickerPopover(
                models: inventory.models.map(\.pickerItem), recentModels: [], modelProviders: [],
                selectedModelID: selection,
                selectModel: { model in
                    state.settings.decisionModel = model.value
                    if let error = state.settings.error { state.workspace.errorToasts.show(error, severity: .error) }
                },
                configureModels: { openModels(.remote) },
                configureLocalModels: { openModels(.local) },
                defaultModel: inventory.automatic, showsFilters: !inventory.models.isEmpty
            )
            Text(inventory.models.isEmpty ? inventory.installGuidance
                 : "This choice applies to all chats and automatic memories in this workspace. Remote models receive the evidence for each judgment.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
        }
    }

    private func openModels(_ location: ModelsLocation) {
        if case .composer = placement { dismiss() }
        switch location {
        case .local: state.localDecisionCatalogRequest = UUID()
        case .remote: state.remoteDecisionCatalogRequest = UUID()
        }
        openWindow(id: location == .local ? "local-models" : "remote-models")
    }
}
