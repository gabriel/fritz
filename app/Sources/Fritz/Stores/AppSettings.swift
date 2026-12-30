import Foundation
import Observation
import Fritz
import FritzUI
import FritzUpdates
import OpenUI

struct WorkerRouting: Codable, Equatable, Sendable {
    enum Optimization: String, Codable, CaseIterable, Sendable {
        case quality, balanced, cost
    }

    struct Target: Codable, Equatable, Sendable {
        static func from(_ option: ChatModelOption) -> Self? {
            guard let id = option.connectionID, option.category == .llm else { return nil }
            return Self(connectionId: id, model: option.modelID, local: option.provider.isNative)
        }

        let connectionId: UUID
        let model: String
        var local: Bool?
        var parameters: [String: String] { ["connectionId": connectionId.uuidString, "model": model] }
        var id: String { "connection:\(connectionId.uuidString):\(model)" }
    }

    var defaultModel: Target?
    var enabled = false
    var decisionModel: String?
    var fast: Target?
    var reasoning: Target?
    // Existing workspaces may have authorized a separate reasoning worker.
    var usePlanModel: Bool?
    private(set) var preference: Optimization?
    var optimization: Optimization {
        get { preference ?? .balanced }
        set { preference = newValue }
    }
    var includeLocalChats = false
    // Older local worker approvals covered only the matching resident chat.
    var allowRemotePlan: Bool?
    // Preserve restrictions saved by earlier versions until explicitly cleared.
    var localOnlySources: Set<String>?

    // When Plan is reserved for chat, complex tasks stay with Worker. If Fast
    // also shares Worker, send its explicit target to the classifier.
    var workerHandlesComplexTasks: Bool { usePlanModel == false && reasoning == nil }
    private var fastTarget: Target? { fast ?? (workerHandlesComplexTasks ? defaultModel : nil) }

    mutating func enableRouting(decision: String) {
        enabled = true
        // Local presets keep complex delegated tasks on the Worker.
        let localWorker = workerHandlesComplexTasks && defaultModel?.local == true
        reasoning = nil
        usePlanModel = !localWorker
        if decisionModel == nil && decision != AppSettings.automaticDecisionModel && !localWorker {
            decisionModel = decision
        }
    }

    func available(in models: [ChatModelOption]) -> Bool {
        guard configured else { return false }
        let targets = enabled ? [defaultModel, fast, usePlanModel == true ? nil : reasoning] : [defaultModel]
        return targets.compactMap { $0 }.allSatisfy { target in
            models.contains { $0.id == target.id && (target.local == nil || target.local == $0.provider.isNative) }
        }
    }

    var configured: Bool {
        guard defaultModel != nil else { return false }
        guard enabled else { return true }
        guard let decisionModel, fastTarget != nil || reasoning != nil || usePlanModel == true else { return false }
        if decisionModel.hasPrefix("remote:") { return decisionModel.count > "remote:".count }
        return NativeModelDescriptor.decisionCatalog.contains { decisionModel == "local:\($0.id)" }
    }

    func matchesPlan(_ model: ChatModelOption) -> Bool {
        guard let defaultModel, defaultModel.local == true else { return true }
        return model.provider.isNative ? defaultModel.id == model.id : allowRemotePlan == true
    }

    func parameters(for model: ChatModelOption?) -> [String: Any]? {
        guard configured, let defaultModel, let model, matchesPlan(model) else { return nil }
        if model.provider.isNative && (enabled || defaultModel.id != model.id) && !includeLocalChats { return nil }
        var parameters: [String: Any] = ["defaultModel": defaultModel.parameters, "includeLocalChats": includeLocalChats]
        parameters["localOnlySources"] = localOnlySources?.sorted()
        if enabled {
            parameters["decisionModel"] = decisionModel
            parameters["fast"] = fastTarget?.parameters
            parameters["optimization"] = optimization.rawValue
            if usePlanModel == true {
                guard let plan = Target.from(model) else { return nil }
                parameters["reasoning"] = plan.parameters
            } else {
                parameters["reasoning"] = reasoning?.parameters
            }
        }
        return parameters
    }
}

/// Project defaults are set in FritzProject.Configuration, independently of legacy settings.
struct OrchestrationSetup: Codable, Equatable, Sendable {
    var skill = false
    var workers = false
    var routing = WorkerRouting()
    // Keep an explicit Custom choice even when its roles match a preset.
    var customPreset: Bool?

    var enabled: Bool {
        get { skill || workers }
        set {
            skill = newValue
            if !newValue { workers = false }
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

    static let defaultDisabledToolGroups: Set<ChatToolGroup> = [.decision]
    var disabledToolGroups = AppSettings.defaultDisabledToolGroups {
        didSet { save(disabledToolGroups, key: "disabledToolGroups") }
    }
    var decisionToolEnabled: Bool {
        get { !disabledToolGroups.contains(.decision) }
        set {
            if newValue { disabledToolGroups.remove(.decision) }
            else { disabledToolGroups.insert(.decision) }
        }
    }

    func projectModel(for id: UUID) throws -> ChatPreferences? {
        try workspace.setting("projectModel.\(id.uuidString)")
    }

    func rememberModel(_ model: ChatModelOption, for id: UUID) throws {
        try workspace.set(ChatPreferences.defaults(for: model), for: "projectModel.\(id.uuidString)")
    }

    var hanchoModel: () -> (id: String, supportsTools: Bool)? = { nil }
    var workerModels: () -> [ChatModelOption] = { [] }
    // Used only to upgrade projects saved before each project owned its setup.
    private(set) var legacyOrchestration = OrchestrationSetup()
    var includeMemories = true { didSet { save(includeMemories, key: "includeMemories") } }
    private(set) var skills: [ChatSkill] = []
    var hasOrchestrationConflict: Bool {
        skills.contains { $0.name == ChatSkill.orchestrationName }
    }
    var orchestrationSkillIssue: String? {
        if case .failure(let error) = ChatSkill.orchestration { return error.localizedDescription }
        if hasOrchestrationConflict {
            return "An imported skill already uses “orchestration”. Remove it in Context → Skills to use the built-in skill."
        }
        return nil
    }

    func activeSkills(for setup: OrchestrationSetup?) -> [ChatSkill] {
        var catalog = disabledToolGroups.contains(.skills) ? [] : skills.filter(\.enabled)
        guard let setup else { return catalog.filter { $0.name != ChatSkill.orchestrationName } }
        if setup.skill, !hasOrchestrationConflict,
           case .success(var skill) = ChatSkill.orchestration {
            skill.enabled = true
            catalog.append(skill)
        }
        return catalog
    }
    private(set) var promptSections: [String: String] = [:]
    private(set) var toolDescriptions: [String: String] = [:]
    private(set) var compactionInstructions: String?
    private(set) var defaultInstructions = AppSettings.builtInInstructions
    private(set) var openUIInstructions = AppSettings.builtInOpenUIInstructions
    var isOpenUIEnabled = true { didSet { save(isOpenUIEnabled, key: "openUIEnabled") } }
    var appearance = AppAppearance.system.rawValue { didSet { save(appearance, key: "appearance") } }
    var webSearchEngine = WebSearchEngine.duckDuckGo { didSet { save(webSearchEngine.rawValue, key: "webSearchEngine") } }
    var updateChannel = AppUpdateChannel.release.rawValue { didSet { save(updateChannel, key: "updateChannel", to: workspace) } }
    var selectedTab = FritzSettingsTab.general.rawValue { didSet { save(selectedTab, key: "settingsTab", to: workspace) } }
    var showsMenuBarExtra = false { didSet { save(showsMenuBarExtra, key: "showsMenuBarExtra") } }
    let memoryGeneration = MemoryGeneration()
    var automaticMemories = false {
        didSet {
            if !automaticMemories { memoryGeneration.cancel() }
            save(automaticMemories, key: "automaticMemories")
        }
    }
    var decisionModel = AppSettings.automaticDecisionModel {
        didSet {
            if oldValue != decisionModel { memoryGeneration.cancel() }
            save(decisionModel, key: "decisionModel")
        }
    }
    var harness = HarnessSettings() { didSet { save(harness, key: "harness") } }
    var quantizedKVCacheModelIDs: Set<String> = [] {
        didSet { save(quantizedKVCacheModelIDs, key: "quantizedKVCacheModelIDs") }
    }
    private(set) var error: String?
    private var canSave = true
    private let database: AppDatabase
    private let workspace: AppDatabase

    init(database: AppDatabase, workspace: AppDatabase? = nil) {
        let workspace = workspace ?? database
        self.workspace = workspace
        self.database = database
        do {
            appearance = try database.setting("appearance") ?? AppAppearance.system.rawValue
            let savedEngine: String? = try database.setting("webSearchEngine")
            webSearchEngine = savedEngine.flatMap(WebSearchEngine.init(rawValue:)) ?? .duckDuckGo
            let savedChannel: String? = try workspace.setting("updateChannel")
            updateChannel = (savedChannel.flatMap(AppUpdateChannel.init(rawValue:)) ?? .release).rawValue
            let savedTab: String? = try workspace.setting("settingsTab")
            let tab = savedTab == "calendar" ? FritzSettingsTab.integrations : savedTab.flatMap(FritzSettingsTab.init(rawValue:))
            selectedTab = (tab ?? .general).rawValue
            showsMenuBarExtra = try database.setting("showsMenuBarExtra") ?? false
            decisionModel = try database.setting("decisionModel") ?? Self.automaticDecisionModel
            automaticMemories = try database.setting("automaticMemories") ?? false
            harness = try database.setting("harness") ?? HarnessSettings()
            disabledToolGroups = try database.setting("disabledToolGroups") ?? Self.defaultDisabledToolGroups
            legacyOrchestration.routing = try database.setting("workerRouting") ?? WorkerRouting()
            let requested: Bool = try database.setting("workerAgentsEnabled") ?? false
            legacyOrchestration.workers = requested && legacyOrchestration.routing.configured
            includeMemories = try database.setting("includeMemories") ?? true
            skills = try database.setting("skills") ?? [.morningBriefing]
            let saved: Bool? = try database.setting("orchestrationSkillEnabled")
            legacyOrchestration.skill = saved ?? false
            // Move only an exact copy of the previously bundled skill. Never replace an import.
            if case .success(let bundled) = ChatSkill.orchestration,
               let index = skills.firstIndex(where: {
                   guard $0.name == bundled.name, $0.description == bundled.description else { return false }
                   let previous = bundled.instructions.replacingOccurrences(
                       of: "Project Settings → Enable Orchestration and review Models",
                       with: "Project Settings → Advanced → Model Roles and Worker Agents")
                   let original = previous.replacingOccurrences(
                       of: "Project Settings → Advanced → Model Roles", with: "Settings → Orchestration → Advanced → Model Roles")
                   return [bundled.instructions, previous, original].contains($0.instructions)
               }) {
                let old = skills.remove(at: index)
                if saved == nil {
                    legacyOrchestration.skill = old.enabled && !disabledToolGroups.contains(.skills)
                    try database.set(legacyOrchestration.skill, for: "orchestrationSkillEnabled")
                }
                try database.set(skills, for: "skills")
            }
            promptSections = try database.setting("promptSections") ?? [:]
            toolDescriptions = try database.setting("toolDescriptions") ?? [:]
            compactionInstructions = try database.setting("compactionInstructions")
            defaultInstructions = try database.setting("defaultInstructions") ?? Self.builtInInstructions
            openUIInstructions = try database.setting("openUIInstructions") ?? Self.builtInOpenUIInstructions
            isOpenUIEnabled = try database.setting("openUIEnabled") ?? true
            quantizedKVCacheModelIDs = try database.setting("quantizedKVCacheModelIDs") ?? []
        } catch {
            canSave = false
            self.error = "Could not restore settings: \(error.localizedDescription)"
            return
        }
        do { try installBundledSkills() }
        catch { self.error = "Could not install skills: \(error.localizedDescription)" }
    }

    private func installBundledSkills() throws {
        // Remember names separately so removing a copy (including a same-name import) sticks.
        let previous: Set<String> = try database.setting("offeredSkills") ?? []
        var offered = previous
        var updated = skills
        for name in ["browser-use", "computer-use"] where !previous.contains(name) {
            if !updated.contains(where: { $0.name == name }) {
                guard updated.count < ChatSkill.maximumCount else { continue }
                updated.append(try ChatSkill.bundled(named: name))
            }
            offered.insert(name)
        }
        if updated != skills { try setSkills(updated) }
        if offered != previous { try database.set(offered, for: "offeredSkills") }
    }

    func setSkills(_ updated: [ChatSkill]) throws {
        guard canSave else { throw AgentFailure(message: "Settings could not be loaded.") }
        guard updated.count <= ChatSkill.maximumCount else {
            throw AgentFailure(message: "Keep up to \(ChatSkill.maximumCount) skills in Fritz.")
        }
        if !hasOrchestrationConflict && updated.contains(where: { $0.name == ChatSkill.orchestrationName }) {
            throw AgentFailure(message: "The name “orchestration” is reserved for project Orchestration. Rename the imported skill.")
        }
        var names = Set<String>()
        for skill in updated where !names.insert(skill.name).inserted {
            throw AgentFailure(message: "Duplicate skill “\(skill.name)”. Remove the existing copy or choose a unique name.")
        }
        let sorted = updated.sorted { $0.name < $1.name }
        try database.set(sorted, for: "skills")
        skills = sorted
    }

    func setPromptSection(_ key: String, text: String?, tool: Bool = false) throws {
        guard canSave else { throw AgentFailure(message: "Settings could not be loaded.") }
        var values = tool ? toolDescriptions : promptSections
        values[key] = try text.map(Self.validatedInstructions)
        try database.set(values, for: tool ? "toolDescriptions" : "promptSections")
        if tool { toolDescriptions = values } else { promptSections = values }
    }

    func setCompactionInstructions(_ input: String) throws {
        guard canSave else { throw AgentFailure(message: "Settings could not be loaded.") }
        let instructions = try Self.validatedInstructions(input)
        try database.set(instructions, for: "compactionInstructions")
        compactionInstructions = instructions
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

    nonisolated static func validatedInstructions(_ input: String) throws -> String {
        let instructions = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard instructions.utf8.count <= instructionByteLimit else {
            throw AgentFailure(message: "Instructions must fit in 16 KB.")
        }
        return instructions
    }

    private func save(_ value: some Encodable, key: String, to store: AppDatabase? = nil) {
        guard canSave else { return }
        do { try (store ?? database).set(value, for: key); error = nil }
        catch { self.error = "Could not save settings: \(error.localizedDescription)" }
    }
}
