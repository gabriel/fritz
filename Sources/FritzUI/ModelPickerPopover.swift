import SwiftUI

/// The model picker and Model Status share the Orchestration symbol.
public struct OrchestrationButton: View {
  public nonisolated static let systemImage = "arrow.triangle.branch"
  private let action: () -> Void

  public init(action: @escaping () -> Void) {
    self.action = action
  }

  public var body: some View {
    Button("Orchestration", systemImage: Self.systemImage, action: action)
      .labelStyle(.iconOnly)
      .help("Orchestration")
  }
}

public struct ModelPickerPopover<Value>: View {
  @Environment(\.fritzPickerStyle) private var style
  let supportedProviders: [PickerProvider]
  let models: [ModelPickerItem<Value>]
  let recentModels: [ModelPickerItem<Value>]
  let modelProviders: [String]
  let selectedModelID: String?
  let runningModelID: String?
  let selectModel: (ModelPickerItem<Value>) -> Void
  let configureModels: (() -> Void)?
  let configureLocalModels: (() -> Void)?
  let configureOrchestration: (() -> Void)?
  let defaultModel: ModelPickerItem<Value>?
  let showsFilters: Bool
  let showsRecents: Bool
  private let initialSearchText: String
  @State private var selectedProvider: PickerProvider?
  @State private var selectedLocal: Bool?

  public init(
    models: [ModelPickerItem<Value>],
    recentModels: [ModelPickerItem<Value>],
    modelProviders: [String],
    selectedModelID: String?,
    runningModelID: String? = nil,
    selectModel: @escaping (ModelPickerItem<Value>) -> Void,
    configureModels: (() -> Void)? = nil,
    initialSearchText: String = "",
    supportedProviders: [PickerProvider] = [],
    configureLocalModels: (() -> Void)? = nil,
    configureOrchestration: (() -> Void)? = nil,
    defaultModel: ModelPickerItem<Value>? = nil,
    showsFilters: Bool = true,
    showsRecents: Bool = true
  ) {
    self.supportedProviders = supportedProviders
    self.models = models
    self.recentModels = recentModels
    self.modelProviders = modelProviders
    self.selectedModelID = selectedModelID
    self.runningModelID = runningModelID
    self.selectModel = selectModel
    self.configureModels = configureModels
    self.configureLocalModels = configureLocalModels
    self.configureOrchestration = configureOrchestration
    self.defaultModel = defaultModel
    self.showsFilters = showsFilters
    self.showsRecents = showsRecents
    self.initialSearchText = initialSearchText
  }

  public var body: some View {
    let filters = providerFilters
    let visible = locationModels.filter { selectedProvider == nil || $0.displayProvider == selectedProvider }
    ModelPickerContent(
      models: visible, recentModels: recentModels, modelProviders: modelProviders,
      selectedModelID: selectedModelID, runningModelID: runningModelID, selectModel: selectModel,
      configureLocalModels: configureLocalModels, defaultModel: defaultModel,
      initialSearchText: initialSearchText, showsRecents: showsRecents,
      filtered: selectedProvider != nil || selectedLocal != nil
    ) {
        if configureLocalModels != nil {
          if let configureModels {
            Button("Remote Models", systemImage: "cloud", action: configureModels)
              .modifier(FritzPanelIconControl(isEmphasized: true))
              .help("Remote Models")
          }
        } else if let configureModels {
          Button(action: configureModels) { managementButtonLabel }
            .buttonStyle(FritzButtonStyle(.inline))
            .accessibilityLabel("Open Models")
            .help("Open Models")
        }
        if let configureOrchestration {
          OrchestrationButton(action: configureOrchestration)
            .modifier(FritzPanelIconControl(isEmphasized: true))
        }
    } filters: {
      if showsFilters {
        PickerFilterHeightLimit {
          ViewThatFits(in: .vertical) {
            providerFilterRows(filters[...])
            ForEach((0..<filters.count).reversed(), id: \.self) { count in
              providerFilterRows(filters.prefix(count), overflow: filters.dropFirst(count))
            }
          }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
      }
    }
  }

  private var managementButtonLabel: some View {
    Image(systemName: "cpu")
      .font(.callout).foregroundStyle(.white)
      .frame(width: 28, height: 28)
      .background(.tint, in: Circle())
  }

  private func providerFilterRows(
    _ providers: ArraySlice<PickerProvider>, overflow: ArraySlice<PickerProvider> = []
  ) -> some View {
    WrappingHStackLayout(spacing: 6) {
      locationFilter("Local", local: true)
      locationFilter("Remote", local: false)
      ForEach(providers) { provider in
        providerFilter(provider)
      }
      if !overflow.isEmpty {
        providerOverflowMenu(overflow)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  private func providerOverflowMenu(_ providers: ArraySlice<PickerProvider>) -> some View {
    let isSelected = providers.contains { $0 == selectedProvider }

    return Menu {
      ForEach(providers) { provider in
        Toggle(provider.displayName, isOn: Binding(
          get: { selectedProvider == provider },
          set: { selectedProvider = $0 ? provider : nil }
        ))
      }
    } label: {
      Image(systemName: "ellipsis")
        .font(.callout.weight(.semibold))
        .foregroundStyle(isSelected ? .primary : .secondary)
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .menuOrder(.fixed)
    .tint(isSelected ? Color.primary : Color.secondary)
    .frame(width: 30, height: 26)
    .background(isSelected ? style.selectionFill : style.quietFill, in: Capsule())
    .overlay { Capsule().stroke(isSelected ? style.border : .clear) }
    .accessibilityLabel("More model filters")
    .accessibilityIdentifier("chat-model-provider-more")
    .help("More model filters")
  }

  // Keep familiar providers first, then fill up to two rows with the remaining providers.
  private var providerFilters: [PickerProvider] {
    let providers = ModelPickerData<Value>.providers(
      from: locationModels, providerOrder: modelProviders, supportedProviders: supportedProviders.filter { provider in
        selectedLocal == nil || (["fritz", "ollaya"].contains(provider.groupID) == selectedLocal)
      }).filter { !$0.isFritzChatProvider }
    let popularIDs = ["openai", "anthropic", "gemini", "ollama", "openrouter"]
    let popular = popularIDs.compactMap { id in providers.first { $0.id == id } }
    var remaining = providers.filter { !popularIDs.contains($0.id) }
    if let basetenIndex = remaining.firstIndex(where: { $0.id == "baseten" }),
      let fireworksIndex = remaining.firstIndex(where: { $0.id == "fireworks" }),
      basetenIndex > fireworksIndex
    {
      remaining.insert(remaining.remove(at: basetenIndex), at: fireworksIndex)
    }
    return popular + remaining
  }

  private func providerFilter(_ provider: PickerProvider) -> some View {
    let isSelected = selectedProvider == provider
    return ModelPickerFilterButton(title: provider.displayName, isSelected: isSelected) {
      selectedProvider = isSelected ? nil : provider
    }
    .accessibilityIdentifier("chat-model-provider-filter-\(provider.id)")
    .help(
      isSelected
        ? "Show models from all providers"
        : "Show only \(provider.displayName) models"
    )
  }

  private var locationModels: [ModelPickerItem<Value>] {
    models.filter { selectedLocal == nil || $0.isLocal == selectedLocal }
  }

  private func locationFilter(_ title: String, local: Bool) -> some View {
    let selected = selectedLocal == local
    return Button {
      selectedLocal = selected ? nil : local
      selectedProvider = nil
    } label: {
      Text(title)
        .font(.callout)
        .foregroundStyle(selected ? .primary : .secondary)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(selected ? style.selectionFill : style.quietFill, in: Capsule())
        .overlay { Capsule().stroke(selected ? style.border : .clear) }
    }
    .buttonStyle(FritzButtonStyle(.inline))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("chat-model-location-filter-" + title.lowercased())
    .help("Show " + title.lowercased() + " models")
  }

}

private struct PickerFilterHeightLimit: Layout {
  // Give ViewThatFits room for two 26-point rows and their spacing,
  // while reporting only the height of the candidate it chooses.
  private let height: CGFloat = 58

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    subviews[0].sizeThatFits(.init(width: proposal.width, height: height))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews[0].place(at: bounds.origin, anchor: .topLeading,
                      proposal: .init(width: bounds.width, height: height))
  }
}
