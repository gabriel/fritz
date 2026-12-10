import Foundation
import Observation
import Fritz
import FritzUpdates
import OpenUI

enum ProjectAccess: String, Codable, CaseIterable {
    case disabled, readOnly, readWrite, commands

    var title: String {
        switch self {
        case .disabled: "Off"
        case .readOnly: "Read Only"
        case .readWrite: "Read & Write"
        case .commands: "Read, Write & Run Commands"
        }
    }

    var detail: String {
        switch self {
        case .disabled: "Fritz does not open attached folders or read their AGENTS.md files."
        case .readOnly: "Fritz can list and read files in attached project folders."
        case .readWrite: "Fritz can also create and edit files and move files to Trash in attached project folders."
        case .commands: "Shell commands run with your macOS user permissions and can reach files outside the attached folder."
        }
    }
}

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
    nonisolated static let builtInOpenUIInstructions = OpenUILibrary.modelInstructions
        + "\nIn Fritz, follow-up buttons and forms add editable text to the chat draft. The user sends it separately."

    private(set) var defaultInstructions = AppSettings.builtInInstructions
    private(set) var inboxModelID: String?
    private(set) var openUIInstructions = AppSettings.builtInOpenUIInstructions
    private(set) var defaultProjectAccess = ProjectAccess.readOnly
    var isOpenUIEnabled = false { didSet { save(isOpenUIEnabled, key: "openUIEnabled") } }
    var appearance = AppAppearance.system.rawValue { didSet { save(appearance, key: "appearance") } }
    var webSearchEngine = WebSearchEngine.duckDuckGo { didSet { save(webSearchEngine.rawValue, key: "webSearchEngine") } }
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
            let savedEngine: String? = try database.setting("webSearchEngine")
            webSearchEngine = savedEngine.flatMap(WebSearchEngine.init(rawValue:)) ?? .duckDuckGo
            let savedChannel: String? = try database.setting("updateChannel")
            updateChannel = (savedChannel.flatMap(AppUpdateChannel.init(rawValue:)) ?? .release).rawValue
            selectedTab = try database.setting("settingsTab") ?? FritzSettingsTab.general.rawValue
            showsStatusBar = try database.setting("showsStatusBar") ?? true
            showsMenuBarExtra = try database.setting("showsMenuBarExtra") ?? false
            decisionModel = try database.setting("decisionModel") ?? Self.automaticDecisionModel
            harness = try database.setting("harness") ?? HarnessSettings()
            defaultProjectAccess = try database.setting("projectAccess") ?? .readOnly
            defaultInstructions = try database.setting("defaultInstructions") ?? Self.builtInInstructions
            inboxModelID = try database.setting("inboxModelID")
            openUIInstructions = try database.setting("openUIInstructions") ?? Self.builtInOpenUIInstructions
            isOpenUIEnabled = try database.setting("openUIEnabled") ?? false
            quantizedKVCacheModelIDs = try database.setting("quantizedKVCacheModelIDs") ?? []
        } catch {
            canSave = false
            self.error = "Could not restore settings: \(error.localizedDescription)"
        }
    }

    func setInboxModel(_ id: String) throws {
        guard canSave else { throw AgentFailure(message: "Settings could not be loaded.") }
        try database.set(id, for: "inboxModelID")
        inboxModelID = id
    }

    func setDefaultInstructions(_ input: String) throws {
        guard canSave else { throw AgentFailure(message: "Settings could not be loaded.") }
        let instructions = try Self.validatedInstructions(input)
        try database.set(instructions, for: "defaultInstructions")
        defaultInstructions = instructions
    }

    func setOpenUIInstructions(_ input: String) throws {
        guard canSave else { throw AgentFailure(message: "Settings could not be loaded.") }
        let instructions = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard instructions.utf8.count <= 8 * 1024 else {
            throw AgentFailure(message: "OpenUI instructions must fit in 8 KiB.")
        }
        try database.set(instructions, for: "openUIInstructions")
        openUIInstructions = instructions
    }

    func setDefaultProjectAccess(_ access: ProjectAccess) throws {
        guard canSave else { throw AgentFailure(message: "Settings could not be loaded.") }
        try database.set(access, for: "projectAccess")
        defaultProjectAccess = access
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
