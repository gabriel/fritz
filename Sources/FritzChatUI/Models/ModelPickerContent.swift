import SwiftUI

/// The same searchable picker for a standalone chat host and Fritz. The host
/// supplies its own filters and extra actions, if it has any.
public struct ModelPickerContent<Value, Actions: View, Filters: View>: View {
  @Environment(\.fritzPickerStyle) private var style
  @State private var searchText = ""
  @FocusState private var isSearchFocused: Bool
  private let models: [ModelPickerItem<Value>]
  private let recentModels: [ModelPickerItem<Value>]
  private let modelProviders: [String]
  private let selectedModelID: String?
  private let runningModelID: String?
  private let selectModel: (ModelPickerItem<Value>) -> Void
  private let configureLocalModels: (() -> Void)?
  private let defaultModel: ModelPickerItem<Value>?
  private let showsRecents: Bool
  private let filtered: Bool
  private let actions: Actions
  private let filters: Filters

  public init(
    models: [ModelPickerItem<Value>], recentModels: [ModelPickerItem<Value>] = [],
    modelProviders: [String] = [], selectedModelID: String?, runningModelID: String? = nil,
    selectModel: @escaping (ModelPickerItem<Value>) -> Void,
    configureLocalModels: (() -> Void)? = nil, defaultModel: ModelPickerItem<Value>? = nil,
    initialSearchText: String = "", showsRecents: Bool = true, filtered: Bool = false,
    @ViewBuilder actions: () -> Actions = { EmptyView() },
    @ViewBuilder filters: () -> Filters = { EmptyView() }
  ) {
    self.models = models
    self.recentModels = recentModels
    self.modelProviders = modelProviders
    self.selectedModelID = selectedModelID
    self.runningModelID = runningModelID
    self.selectModel = selectModel
    self.configureLocalModels = configureLocalModels
    self.defaultModel = defaultModel
    self.showsRecents = showsRecents
    self.filtered = filtered
    self.actions = actions()
    self.filters = filters()
    _searchText = State(initialValue: initialSearchText)
  }

  public var body: some View {
    let showsUnfilteredSections = query.isEmpty && !filtered
    let sections = showsUnfilteredSections ? unfilteredSections : []
    let visibleModels =
      showsUnfilteredSections
      ? sections.flatMap(\.models)
      : ModelPickerData<Value>.search(models, query: query)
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
        }
        actions
      }
      .padding(12)
      .fixedSize(horizontal: false, vertical: true)

      filters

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

}

package struct ModelPickerFilterButton: View {
  @Environment(\.fritzPickerStyle) private var style
  @State private var isHovered = false
  let title: String
  let isSelected: Bool
  let action: () -> Void

  package init(title: String, isSelected: Bool, action: @escaping () -> Void) {
    self.title = title
    self.isSelected = isSelected
    self.action = action
  }

  package var body: some View {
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
