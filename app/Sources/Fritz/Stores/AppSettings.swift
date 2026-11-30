import Foundation
import Observation
import Fritz
import FritzUpdates

struct HarnessSettings: Codable, Equatable, Sendable {
    var automaticCompaction = true
    var contextTokens = 0
    var reserveTokens = 0
    var keepRecentTokens = 0

    var requestParameters: [String: Any] {
        var parameters: [String: Any] = ["automaticCompaction": automaticCompaction]
        if contextTokens > 0 { parameters["contextTokens"] = contextTokens }
        if reserveTokens > 0 { parameters["reserveTokens"] = reserveTokens }
        if keepRecentTokens > 0 { parameters["keepRecentTokens"] = keepRecentTokens }
        return parameters
    }
}

@MainActor @Observable final class AppSettings {
    nonisolated static let builtInInstructions = "You are Fritz, a helpful assistant."
    nonisolated static let automaticDecisionModel = "automatic"
    nonisolated static let instructionByteLimit = 16 * 1024

    private(set) var defaultInstructions = AppSettings.builtInInstructions
    var appearance = AppAppearance.system.rawValue { didSet { save(appearance, key: "appearance") } }
    var updateChannel = AppUpdateChannel.release.rawValue { didSet { save(updateChannel, key: "updateChannel") } }
    var selectedTab = FritzSettingsTab.general.rawValue { didSet { save(selectedTab, key: "settingsTab") } }
    var showsStatusBar = true { didSet { save(showsStatusBar, key: "showsStatusBar") } }
    var showsMenuBarExtra = false { didSet { save(showsMenuBarExtra, key: "showsMenuBarExtra") } }
    var decisionModel = AppSettings.automaticDecisionModel { didSet { save(decisionModel, key: "decisionModel") } }
    var harness = HarnessSettings() { didSet { save(harness, key: "harness") } }
    var quantizedKVCacheModelIDs: Set<String> = [] {
        didSet { save(quantizedKVCacheModelIDs, key: "quantizedKVCacheModelIDs") }
    }
    private(set) var error: String?
    private var canSave = true
    private let database: AppDatabase

    init(database: AppDatabase) {
        self.database = database
        do {
            appearance = try database.setting("appearance") ?? AppAppearance.system.rawValue
            let savedChannel: String? = try database.setting("updateChannel")
            updateChannel = (savedChannel.flatMap(AppUpdateChannel.init(rawValue:)) ?? .release).rawValue
            selectedTab = try database.setting("settingsTab") ?? FritzSettingsTab.general.rawValue
            showsStatusBar = try database.setting("showsStatusBar") ?? true
            showsMenuBarExtra = try database.setting("showsMenuBarExtra") ?? false
            decisionModel = try database.setting("decisionModel") ?? Self.automaticDecisionModel
            harness = try database.setting("harness") ?? HarnessSettings()
            defaultInstructions = try database.setting("defaultInstructions") ?? Self.builtInInstructions
            quantizedKVCacheModelIDs = try database.setting("quantizedKVCacheModelIDs") ?? []
        } catch {
            canSave = false
            self.error = "Could not restore settings: \(error.localizedDescription)"
        }
    }

    func setDefaultInstructions(_ input: String) throws {
        guard canSave else { throw AgentFailure(message: "Settings could not be loaded.") }
        let instructions = try Self.validatedInstructions(input)
        try database.set(instructions, for: "defaultInstructions")
        defaultInstructions = instructions
    }

    nonisolated static func validatedInstructions(_ input: String) throws -> String {
        let instructions = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard instructions.utf8.count <= instructionByteLimit else {
            throw AgentFailure(message: "Instructions must fit in 16 KB.")
        }
        return instructions
    }

    private func save(_ value: some Encodable, key: String) {
        guard canSave else { return }
        do { try database.set(value, for: key); error = nil }
        catch { self.error = "Could not save settings: \(error.localizedDescription)" }
    }
}
