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

        var pickerItem: ModelPickerItem<String> {
            let isLocal = id.hasPrefix("local:")
            let provider = isLocal ? PickerProvider(.ollaya)
                : PickerProvider(id: "remote-decision", displayName: "Remote Decision Models", groupID: "remote-decision")
            return .init(id: id, value: id, displayName: displayName,
                         modelID: modelId, provider: provider, isInstalled: isLocal)
        }
    }

    let models: [Model]
    let automaticModelId: String?
    let installGuidance: String

    var automatic: ModelPickerItem<String> {
        let id = AppSettings.automaticDecisionModel
        return .init(id: id, value: id, displayName: "Automatic", modelID: id, provider: .init(.ollaya))
    }

    func buttonTitle(for preference: String) -> String {
        let automatic = preference == AppSettings.automaticDecisionModel
        let id = automatic ? automaticModelId : preference
        return models.first { $0.id == id }?.displayName ?? (automatic ? "Decision Model…" : "Unavailable Model")
    }
}

struct DecisionModelPicker: View {
    enum Placement { case composer, settings }
    let placement: Placement
    @Environment(FritzState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appearsActive) private var appearsActive
    @State private var inventory: DecisionModelInventory?
    @State private var error: String?
    @State private var refresh = UUID()
    @State private var isPresented = false

    private var selection: String { state.settings.decisionModel }

    private var title: String {
        if error != nil { return "Unavailable" }
        return inventory?.buttonTitle(for: selection) ?? "Loading…"
    }

    private var summary: String {
        guard selection == AppSettings.automaticDecisionModel, error == nil, let inventory else { return title }
        return inventory.automaticModelId == nil ? "No decision model available" : "Automatic · \(title)"
    }

    private var runningDecisionModel: String? {
        // Stop retains the session until the agent confirms that the worker has exited.
        NativeModelDescriptor.decisionCatalog.first { model in
            let status = state.localModels.sessions[model.id]?.status
            return status == .running || status == .stopping
        }?.id
    }

    var body: some View {
        Group {
            switch placement {
            case .composer: button
            case .settings: content
            }
        }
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

    private var button: some View {
        Button {
            refresh = UUID()
            isPresented = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle")
                Text(title).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(FritzButtonStyle(.floating, size: .small))
        .accessibilityLabel("Choose Decision Model")
        .accessibilityValue(summary)
        .help("Decision Model · \(summary)")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) { content.frame(width: 440).frame(minHeight: 260) }
    }

    @ViewBuilder private var content: some View {
        if let error {
            ContentUnavailableView {
                Label("Decision Models Unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Retry") { refresh = UUID() }
            }
        } else if let inventory {
            switch placement {
            case .settings:
                FritzDecisionSettingsView(settings: state.settings, inventory: inventory, openModels: openModels)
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
                    isPresented = false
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
        isPresented = false
        switch location {
        case .local: state.localDecisionCatalogRequest = UUID()
        case .remote: state.remoteDecisionCatalogRequest = UUID()
        }
        openWindow(id: location == .local ? "local-models" : "remote-models")
    }
}
