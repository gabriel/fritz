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
  @State private var searchText = ""
  @State private var selectedProvider: PickerProvider?
  @State private var selectedLocal: Bool?
  @FocusState private var isSearchFocused: Bool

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
    _searchText = State(initialValue: initialSearchText)
  }

  public var body: some View {
    let filters = providerFilters
    let showsUnfilteredSections = query.isEmpty && selectedProvider == nil && selectedLocal == nil
    let sections = showsUnfilteredSections ? unfilteredSections : []
    let visibleModels =
      showsUnfilteredSections
      ? sections.flatMap(\.models)
      : filteredModels
    let showsSourceName =
      Set(
        visibleModels.map { $0.displayProvider.displayName }
      ).count > 1

    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
        TextField("Search models", text: $searchText)
          .textFieldStyle(.plain)
          .font(.body)
          .focused($isSearchFocused)
        Button("Clear search", systemImage: "xmark.circle.fill") {
          searchText = ""
          isSearchFocused = true
        }
        .labelStyle(.iconOnly)
        .buttonStyle(FritzButtonStyle(.inline))
        .foregroundStyle(.secondary)
        .opacity(searchText.isEmpty ? 0 : 1)
        .disabled(searchText.isEmpty)
        .accessibilityHidden(searchText.isEmpty)

        if let configureLocalModels {
          Button("Local Models", systemImage: "cpu", action: configureLocalModels)
            .modifier(FritzPanelIconControl(isEmphasized: true))
            .help("Local Models")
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
      }
      .padding(12)
      .fixedSize(horizontal: false, vertical: true)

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

      ScrollView {
        LazyVStack(alignment: .leading, spacing: 2) {
          if let defaultModel, !ModelPickerData<Value>.search([defaultModel], query: query).isEmpty {
            ChatModelPickerListRow(model: defaultModel, selectedModelID: selectedModelID,
              showsSourceName: false, selectModel: selectModel)
          }
          if showsUnfilteredSections {
            ForEach(sections) { section in
              let sectionShowsSourceName =
                Set(
                  section.models.map { $0.displayProvider.displayName }
                ).count > 1

              // Keep repeated recent/provider models in separate identity scopes.
              Section {
                ForEach(section.models) { model in
                  ChatModelPickerListRow(model: model, selectedModelID: selectedModelID,
                    showsSourceName: sectionShowsSourceName, selectModel: selectModel)
                }
              } header: {
                Text(section.title)
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.secondary)
                  .padding(.top, 10)
                  .padding(.bottom, 4)
                  .accessibilityAddTraits(.isHeader)

              }
            }
          } else {
            ForEach(visibleModels) { model in
              ChatModelPickerListRow(
                model: model,
                selectedModelID: selectedModelID,
                showsSourceName: showsSourceName,
                selectModel: selectModel
              )
            }
          }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .padding(.top, 4)
    }
    .frame(width: 440, height: 380)
    .background(style.background)
    .onAppear {
      isSearchFocused = true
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

  private var query: String {
    searchText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var unfilteredSections: [ModelPickerSection<Value>] {
    ModelPickerData<Value>.sections(
      from: models,
      recentModels: recentModels,
      providerOrder: modelProviders,
      selectedModelID: selectedModelID,
      runningModelID: runningModelID,
      recentLimit: showsRecents ? 5 : 0
    )
  }

  private var filteredModels: [ModelPickerItem<Value>] {
    let providerModels: [ModelPickerItem<Value>]
    if let selectedProvider {
      providerModels = locationModels.filter { $0.displayProvider == selectedProvider }
    } else {
      providerModels = locationModels
    }

    guard !query.isEmpty else { return providerModels }
    return ModelPickerData<Value>.search(providerModels, query: query)
  }
}

struct ModelPickerFilterButton: View {
  @Environment(\.fritzPickerStyle) private var style
  @State private var isHovered = false
  let title: String
  let isSelected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(.callout)
        .foregroundStyle(isSelected ? .primary : .secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(fill, in: Capsule())
        .overlay { Capsule().stroke(isSelected ? style.border : .clear) }
    }
    .buttonStyle(FritzButtonStyle(.inline))
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .onHover { isHovered = $0 }
  }

  private var fill: Color {
    if isSelected { return style.selectionFill }
    return isHovered ? style.hoverFill : style.quietFill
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

private struct ChatModelPickerListRow<Value>: View {
  @Environment(\.dismiss) private var dismiss
  let model: ModelPickerItem<Value>
  let selectedModelID: String?
  let showsSourceName: Bool
  let selectModel: (ModelPickerItem<Value>) -> Void

  var body: some View {
    Button(action: select) {
      ChatModelPickerRow(
        model: model,
        isSelected: model.id == selectedModelID,
        showsSourceName: showsSourceName
      )
    }
    .buttonStyle(FritzButtonStyle(.inline))
    .help(model.details ?? model.modelID)
    .accessibilityAddTraits(model.id == selectedModelID ? .isSelected : [])
  }

  private func select() {
    selectModel(model)
    dismiss()
  }
}

private struct ChatModelPickerRow<Value>: View {
  @Environment(\.fritzPickerStyle) private var style
  let model: ModelPickerItem<Value>
  let isSelected: Bool
  let showsSourceName: Bool
  @State private var isHovered = false

  var body: some View {
    HStack(spacing: 8) {
      Text(model.displayName)
        .lineLimit(1)
        .truncationMode(.middle)

      Spacer(minLength: 12)

      if let badge = model.badge {
        Image(systemName: badge.systemImage)
          .foregroundStyle(.secondary)
          .help(badge.help)
          .accessibilityLabel(badge.accessibilityLabel)
      }

      if showsSourceName && !model.displayProvider.isFritzChatProvider {
        Text(model.displayProvider.displayName)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }

      Image(systemName: "checkmark")
        .font(.body.weight(.semibold))
        .opacity(isSelected ? 1 : 0)
        .accessibilityHidden(true)
    }
    .font(.body)
    .foregroundStyle(.primary)
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      isSelected
        ? style.selectionFill
        : isHovered ? style.hoverFill : Color.clear,
      in: RoundedRectangle(cornerRadius: 10)
    )
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
  }
}
