import FritzUI
import SwiftUI
import XCTest

final class PickerTests: XCTestCase {
  private func model(
    _ id: String, group: String = "rel", display: String? = nil, recommended: Bool = true,
    installed: Bool = false
  ) -> ModelPickerItem<String> {
    .init(
      id: id, value: "host:\(id)", displayName: id, modelID: id,
      provider: .init(id: display ?? group, displayName: display ?? group, groupID: group),
      sourceName: "Work account", isRecommended: recommended, isInstalled: installed)
  }

  func testModelLocationsKeepServiceConnectionsRemote() {
    XCTAssertTrue(model("download", group: "fritz").isLocal)
    XCTAssertTrue(model("decision-download", group: "ollaya").isLocal)
    XCTAssertFalse(model("service", group: "ollama").isLocal)
    XCTAssertFalse(model("gateway", group: "openai-compatible").isLocal)
  }

  func testSectionsKeepRecentIdentityScopedAndSeparateHostedAdapters() {
    let models = [
      model("local"), model("generic", group: "compatible"),
      model("aws", group: "compatible", display: "bedrock"),
      model("installed", group: "fritz", installed: true), model("download", group: "fritz"),
    ]
    let sections = ModelPickerData.sections(
      from: models, recentModels: [models[0], model("deleted")],
      providerOrder: ["compatible", "rel"])
    XCTAssertEqual(sections.map(\.title), ["Recent", "Installed", "compatible", "bedrock", "rel", "Local"])
    XCTAssertEqual(sections.first { $0.id == .installed }?.models.map(\.id), ["installed"])
    XCTAssertEqual(sections.last?.models.map(\.id), ["download"])
    XCTAssertEqual(sections.first?.models.map(\.id), ["local"])
    XCTAssertEqual(sections.first { $0.id == .provider("rel") }?.models.first?.value, "host:local")
    XCTAssertNotEqual(sections.first?.id, sections.first { $0.id == .provider("rel") }?.id)
  }

  func testProviderFiltersIncludeUnconfiguredPresetsAndKeepSelectedProviderFirst() {
    let models = [model("selected", group: "compatible", display: "bedrock")]
    let supported: [PickerProvider] = [
      .init(id: "compatible", displayName: "Compatible", groupID: "compatible"),
      .init(id: "bedrock", displayName: "Bedrock", groupID: "compatible"),
      .init(id: "anthropic", displayName: "Anthropic", groupID: "anthropic"),
    ]
    let filters = ModelPickerData.providers(
      from: models, providerOrder: ["compatible", "anthropic"],
      selectedModelID: "selected", supportedProviders: supported)
    XCTAssertEqual(filters.map(\.id), ["bedrock", "compatible", "anthropic"])
    XCTAssertEqual(ModelPickerData<String>.providers(
      from: [], providerOrder: [], supportedProviders: supported).map(\.id),
      ["compatible", "bedrock", "anthropic"])
  }

  func testProviderSectionsIncludeAllChoicesBeyondRecommendations() {
    let choices = (1...8).map { model("choice-\($0)", recommended: $0 < 3) }
    let sections = ModelPickerData.sections(from: choices, recentModels: [], providerOrder: ["rel"])
    XCTAssertEqual(sections.count, 1)
    XCTAssertEqual(sections[0].models.map(\.id), choices.map(\.id))
  }

  func testSelectedInstalledModelLeadsRecentWithoutRepeatingInInstalled() {
    let selected = model("selected", group: "fritz", installed: true)
    let other = model("other", group: "fritz", installed: true)
    let recent = model("remote")
    let sections = ModelPickerData.sections(
      from: [other, selected, recent], recentModels: [recent], providerOrder: ["rel"],
      selectedModelID: selected.id)

    XCTAssertEqual(sections.first?.id, .recent)
    XCTAssertEqual(sections.first?.models.map(\.id), ["selected", "remote"])
    XCTAssertEqual(sections.first { $0.id == .installed }?.models.map(\.id), ["other"])
  }

  func testRunningModelFollowsSelectionInRecentWithoutDuplicates() {
    let running = model("running", group: "fritz", installed: true)
    let history = [model("newer"), running, model("older")]
    func recentIDs(selected: String?, recents: [ModelPickerItem<String>]) -> [String] {
      let sections = ModelPickerData.sections(
        from: history, recentModels: recents, providerOrder: ["rel"],
        selectedModelID: selected, runningModelID: running.id, recentLimit: 2)
      return sections.first { $0.id == .recent }?.models.map(\.id) ?? []
    }

    XCTAssertEqual(recentIDs(selected: nil, recents: history), ["running", "newer"])
    XCTAssertEqual(recentIDs(selected: running.id, recents: history), ["running", "newer"])
    XCTAssertEqual(recentIDs(selected: "newer", recents: history), ["newer", "running"])
    XCTAssertEqual(recentIDs(selected: "older", recents: []), ["older", "running"])
  }

  func testPickerWithoutRecentKeepsSelectionInProviderSection() {
    let sections = ModelPickerData.sections(
      from: [model("other"), model("selected")], recentModels: [], providerOrder: ["rel"],
      selectedModelID: "selected", recentLimit: 0)

    XCTAssertEqual(sections.map(\.id), [.provider("rel")])
    XCTAssertEqual(sections.first?.models.map(\.id), ["other", "selected"])
  }

  func testRecommendationsPreserveSelectionAndBalanceHostGroups() {
    let models = [
      model("local"), model("jev", group: "jev"), model("cloud", group: "openai"),
      model("embedding", recommended: false),
    ]
    let selected = ModelPickerData.recommendations(
      from: models, providerOrder: ["rel", "jev", "openai"], selectedModelID: "embedding", limit: 3)
    XCTAssertEqual(selected.map(\.id), ["embedding", "jev", "cloud"])
    XCTAssertTrue(
      ModelPickerData.recommendations(
        from: models, providerOrder: [], selectedModelID: nil, limit: 0
      ).isEmpty)
    XCTAssertEqual(ModelPickerData.search(models, query: " work ACCOUNT ").count, 4)
  }

  func testProviderSearchCategoriesAndOriginalValues() {
    let local = ProviderPickerItem(
      id: "rel", value: 42, name: "REL", categoryIDs: ["local"], badgeText: "local")
    let remote = ProviderPickerItem(
      id: "jev", value: 73, name: "TypeSafe AI", categoryIDs: ["remote"])
    let categories: [PickerCategory] = [
      .all, .init(id: "local", title: "Local", help: "REL and Ollama"),
    ]
    XCTAssertEqual(
      ProviderPickerData.filtered([remote, local], categories: categories, query: "LOCAL").map(
        \.value), [42])
    XCTAssertTrue(
      ProviderPickerData.filtered(
        [remote, local], categories: categories, categoryID: "remote", query: "REL"
      ).isEmpty)
  }

  @MainActor func testPublicViewsAcceptHostValuesAndBrandingWithoutFritzModels() {
    let item = model("local")
    _ = ModelPickerPopover(
      models: [item], recentModels: [], modelProviders: ["rel"], selectedModelID: item.id,
      selectModel: { _ in }, configureModels: {})
    let provider = ProviderPickerItem(id: "rel", value: 1, name: "REL")
    _ = ProviderPicker(
      selection: provider, providers: [provider], categories: [.all], onSelect: { _ in })
    _ = ProviderPickerContent(
      selection: provider, categories: [.all], providers: [provider], onSelect: { _ in })
    _ = FritzButtonStyle(.toolbar)
    _ = FritzGlassControlGroup()
    _ = FritzPanelIconControl(isEmphasized: true)
  }
}
