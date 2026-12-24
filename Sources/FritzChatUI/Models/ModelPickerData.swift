import Foundation

public struct ModelPickerSection<Value>: Identifiable {
  public enum ID: Hashable {
    case recent
    case installed
    case provider(String)
  }
  public let id: ID
  public let title: String
  public let models: [ModelPickerItem<Value>]
}

public enum ModelPickerData<Value> {
  public static func providers(
    from models: [ModelPickerItem<Value>], providerOrder: [String], selectedModelID: String? = nil,
    supportedProviders: [PickerProvider] = []
  ) -> [PickerProvider] {
    let choices = supportedProviders + models.map(\.displayProvider)
    let byGroup = Dictionary(grouping: choices, by: \.groupID)
    var seenGroups = Set<String>()
    var seenProviders = Set<String>()
    var providers: [PickerProvider] = []
    for group in providerOrder + choices.map(\.groupID) where seenGroups.insert(group).inserted {
      for provider in byGroup[group] ?? [] where seenProviders.insert(provider.id).inserted {
        providers.append(provider)
      }
    }
    if let selectedProvider = models.first(where: { $0.id == selectedModelID })?.displayProvider,
      let index = providers.firstIndex(where: { $0.id == selectedProvider.id })
    {
      providers.insert(providers.remove(at: index), at: 0)
    }
    return providers
  }

  public static func sections(
    from models: [ModelPickerItem<Value>], recentModels: [ModelPickerItem<Value>],
    providerOrder: [String], selectedModelID: String? = nil, runningModelID: String? = nil,
    recentLimit: Int = 5, providerLimit: Int = .max
  ) -> [ModelPickerSection<Value>] {
    var sections: [ModelPickerSection<Value>] = []
    var remaining = models
    var candidates: [ModelPickerItem<Value>] = []
    if recentLimit > 0, let selectedModelID,
      let index = remaining.firstIndex(where: { $0.id == selectedModelID })
    {
      candidates.append(remaining.remove(at: index))
    }
    if let runningModelID, let running = remaining.first(where: { $0.id == runningModelID }) {
      candidates.append(running)
    }
    let available = Set(remaining.map(\.id))
    for model in recentModels where available.contains(model.id) && model.id != runningModelID {
      candidates.append(model)
    }
    let recent = Array(candidates.prefix(max(0, recentLimit)))
    if !recent.isEmpty { sections.append(.init(id: .recent, title: "Recent", models: recent)) }
    let installed = remaining.filter(\.isInstalled)
    if !installed.isEmpty {
      sections.append(.init(id: .installed, title: "Installed", models: installed))
    }
    for provider in providers(
      from: models, providerOrder: providerOrder, selectedModelID: selectedModelID
    ) {
      let visible = Array(
        remaining.filter { !$0.isInstalled && $0.displayProvider.id == provider.id }.prefix(
          max(0, providerLimit)))
      if !visible.isEmpty {
        sections.append(
          .init(id: .provider(provider.id), title: provider.modelSectionName, models: visible))
      }
    }
    return sections
  }

  public static func search(_ models: [ModelPickerItem<Value>], query: String) -> [ModelPickerItem<
    Value
  >] {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return models }
    return models.filter {
      $0.displayName.localizedStandardContains(query) || $0.modelID.localizedStandardContains(query)
        || $0.displayProvider.displayName.localizedStandardContains(query)
        || $0.displayProvider.modelSectionName.localizedStandardContains(query)
        || $0.sourceName?.localizedStandardContains(query) == true
    }
  }
  public static func recommendations(
    from options: [ModelPickerItem<Value>],
    providerOrder: [String],
    selectedModelID: String?,
    limit: Int
  ) -> [ModelPickerItem<Value>] {
    guard limit > 0 else { return [] }

    let selectedModel = selectedModelID.flatMap { selectedModelID in
      options.first { $0.id == selectedModelID }
    }
    var recommendations = selectedModel.map { [$0] } ?? []
    guard recommendations.count < limit else { return recommendations }

    let availableProviders = Set(options.map { $0.displayProvider.groupID })
    var seenProviders: Set<String> = []
    let orderedProviders = (providerOrder + options.map { $0.displayProvider.groupID }).filter {
      provider in
      availableProviders.contains(provider) && seenProviders.insert(provider).inserted
    }
    let recommendedByProvider = Dictionary(
      grouping: options.filter { option in
        option.id != selectedModelID
          && option.isRecommended
      },
      by: { $0.displayProvider.groupID }
    )
    var nextIndexByProvider: [String: Int] = [:]

    func appendNextRecommendation(for provider: String) -> Bool {
      let nextIndex = nextIndexByProvider[provider, default: 0]
      guard let providerModels = recommendedByProvider[provider],
        nextIndex < providerModels.count
      else {
        return false
      }
      recommendations.append(providerModels[nextIndex])
      nextIndexByProvider[provider] = nextIndex + 1
      return true
    }

    for provider in orderedProviders where provider != selectedModel?.displayProvider.groupID {
      guard recommendations.count < limit else { return recommendations }
      _ = appendNextRecommendation(for: provider)
    }

    while recommendations.count < limit {
      var appendedRecommendation = false
      for provider in orderedProviders {
        guard recommendations.count < limit else { return recommendations }
        appendedRecommendation =
          appendNextRecommendation(for: provider)
          || appendedRecommendation
      }
      guard appendedRecommendation else { break }
    }
    return recommendations
  }
}
