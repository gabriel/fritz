import Fritz
import SwiftUI

extension PickerProvider {
  public init(_ provider: AIProviderKind) {
    self.init(id: provider.rawValue, displayName: provider.name, groupID: provider.rawValue)
  }
}

extension ModelPickerItem {
  public var isLocal: Bool { ["fritz", "ollaya"].contains(displayProvider.groupID) }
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

// Chat exposes only language-model providers; decision models have their own configuration.
extension PickerProvider {
  public static var chatProviders: [Self] {
    AIProviderPreset.allCases.filter { $0.category == .llm }.map {
      Self(id: $0.id, displayName: $0.displayName, groupID: $0.provider.rawValue)
    }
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
    ChatModelPickerField(label, title: title, selectedTitle: selectedTitle, isPresented: $isPresented) {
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
