import Fritz
import SwiftUI

/// A display identity may differ from its adapter group (for example Bedrock
/// and generic OpenAI-compatible endpoints). IDs are supplied by the host.
public struct PickerProvider: Identifiable, Hashable, Sendable {
  public let id: String
  public let displayName: String
  public let groupID: String
  public init(id: String, displayName: String, groupID: String) {
    self.id = id
    self.displayName = displayName
    self.groupID = groupID
  }

  public init(_ provider: AIProviderKind) {
    self.init(id: provider.rawValue, displayName: provider.name, groupID: provider.rawValue)
  }

  var isFritzChatProvider: Bool { groupID == AIProviderKind.fritz.rawValue }
  var modelSectionName: String { isFritzChatProvider ? "Local" : displayName }
}

public struct PickerBadge: Equatable, Sendable {
  public let systemImage: String
  public let help: String
  public let accessibilityLabel: String
  public init(systemImage: String, help: String, accessibilityLabel: String) {
    self.systemImage = systemImage
    self.help = help
    self.accessibilityLabel = accessibilityLabel
  }
}

/// Presentation data with the original host value returned on selection.
/// No persistence, provider protocols, or credential handling lives in FritzUI.
public struct ModelPickerItem<Value>: Identifiable {
  public let id: String
  public let value: Value
  public let displayName: String
  public let modelID: String
  public let displayProvider: PickerProvider
  public let sourceName: String?
  public let isRecommended: Bool
  public let badge: PickerBadge?
  public let isLocal: Bool
  public let isInstalled: Bool
  public let details: String?
  public init(
    id: String, value: Value, displayName: String, modelID: String,
    provider: PickerProvider, sourceName: String? = nil,
    isRecommended: Bool = true, badge: PickerBadge? = nil, isInstalled: Bool = false, details: String? = nil
  ) {
    self.id = id
    self.value = value
    self.displayName = displayName
    self.modelID = modelID
    self.displayProvider = provider
    self.sourceName = sourceName
    self.isRecommended = isRecommended
    self.badge = badge
    self.isLocal = ["fritz", "ollaya"].contains(provider.groupID)
    self.isInstalled = isInstalled
    self.details = details
  }
}

public struct ProviderPickerItem<Value>: Identifiable {
  public let id: String
  public let value: Value
  public let name: String
  public let categoryIDs: Set<String>
  public let badgeText: String?
  public init(
    id: String, value: Value, name: String, categoryIDs: Set<String> = [], badgeText: String? = nil
  ) {
    self.id = id
    self.value = value
    self.name = name
    self.categoryIDs = categoryIDs
    self.badgeText = badgeText
  }
}

public struct PickerCategory: Identifiable, Hashable, Sendable {
  public let id: String
  public let title: String
  public let help: String
  public init(id: String, title: String, help: String) {
    self.id = id
    self.title = title
    self.help = help
  }
  public static let all = Self(id: "all", title: "All", help: "Show all providers")
}

public struct PickerStyle: Sendable {
  public var background: Color
  public var selectionFill: Color
  public var hoverFill: Color
  public var quietFill: Color
  public var border: Color
  public init(
    background: Color = Color(nsColor: .textBackgroundColor),
    selectionFill: Color = Color.primary.opacity(0.11),
    hoverFill: Color = Color.primary.opacity(0.055),
    quietFill: Color = Color.primary.opacity(0.035),
    border: Color = Color(nsColor: .separatorColor).opacity(0.72)
  ) {
    self.background = background
    self.selectionFill = selectionFill
    self.hoverFill = hoverFill
    self.quietFill = quietFill
    self.border = border
  }
}

private struct PickerStyleKey: EnvironmentKey { static let defaultValue = PickerStyle() }
extension EnvironmentValues {
  var fritzPickerStyle: PickerStyle {
    get { self[PickerStyleKey.self] }
    set { self[PickerStyleKey.self] = newValue }
  }
}
extension View {
  public func fritzPickerStyle(_ style: PickerStyle) -> some View {
    environment(\.fritzPickerStyle, style)
  }
}

// Chat exposes only language-model providers; decision models have their own configuration.
extension PickerProvider {
  public static var chatProviders: [Self] {
    AIProviderPreset.allCases.filter { $0.category == .llm }.map {
      Self(id: $0.id, displayName: $0.displayName, groupID: $0.provider.rawValue)
    }
  }
}

/// Compact composer display shared by hosts, with optional thinking/speed details.
public struct ModelPickerLabel: View {
  let title: String
  let details: [String]
  public init(title: String, details: [String] = []) {
    self.title = title; self.details = details
  }
  public var body: some View {
    HStack(spacing: 6) {
      Text(title).lineLimit(1).truncationMode(.tail)
      ForEach(Array(details.enumerated()), id: \.offset) { _, detail in
        Text(detail).foregroundStyle(.secondary).fixedSize()
      }
      Image(systemName: "chevron.down")
        .font(.caption).foregroundStyle(.secondary).fixedSize()
    }
    .font(.body).foregroundStyle(.primary)
    .padding(.horizontal, 5).padding(.vertical, 4)
    .contentShape(Rectangle())
  }
}

/// A labeled model picker for forms and sheets.
public struct ModelPickerField<Value>: View {
  let label: LocalizedStringKey
  let placeholder: String
  let selectedTitle: String?
  let models: [ModelPickerItem<Value>]
  let recentModels: [ModelPickerItem<Value>]
  let selectedModelID: String?
  let defaultModel: ModelPickerItem<Value>?
  let showsFilters: Bool
  let configureModels: (() -> Void)?
  let configureLocalModels: (() -> Void)?
  let selectModel: (Value) -> Void
  @State private var isPresented = false

  public init(
    _ label: LocalizedStringKey, models: [ModelPickerItem<Value>], selectedModelID: String?,
    selectedTitle: String? = nil, placeholder: String = "Choose Model…", recentModels: [ModelPickerItem<Value>] = [],
    defaultModel: ModelPickerItem<Value>? = nil, showsFilters: Bool = true,
    configureModels: (() -> Void)? = nil, configureLocalModels: (() -> Void)? = nil,
    selectModel: @escaping (Value) -> Void
  ) {
    self.label = label
    self.placeholder = placeholder
    self.selectedTitle = selectedTitle
    self.models = models
    self.recentModels = recentModels
    self.selectedModelID = selectedModelID
    self.defaultModel = defaultModel
    self.showsFilters = showsFilters
    self.configureModels = configureModels
    self.configureLocalModels = configureLocalModels
    self.selectModel = selectModel
  }

  public var body: some View {
    let selectedModel = models.first { $0.id == selectedModelID }
      ?? defaultModel.flatMap { $0.id == selectedModelID ? $0 : nil }
    let title = selectedModel?.displayName ?? placeholder
    LabeledContent(label) {
      Button {
        isPresented = true
      } label: {
        ModelPickerLabel(title: selectedTitle ?? title)
          .help(title)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(label))
      .accessibilityValue(title)
      .popover(isPresented: $isPresented) {
        ModelPickerPopover(
          models: models, recentModels: recentModels, modelProviders: [],
          selectedModelID: selectedModelID, selectModel: { model in
            isPresented = false
            selectModel(model.value)
          },
          configureModels: dismissingAction(configureModels),
          configureLocalModels: dismissingAction(configureLocalModels),
          defaultModel: defaultModel, showsFilters: showsFilters, showsRecents: !recentModels.isEmpty
        )
        .multilineTextAlignment(.leading)
      }
    }
  }

  private func dismissingAction(_ action: (() -> Void)?) -> (() -> Void)? {
    action.map { action in
      {
        isPresented = false
        action()
      }
    }
  }
}
