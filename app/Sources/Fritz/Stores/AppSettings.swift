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

struct PersonalMemoryEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
}

@MainActor @Observable final class AppSettings {
    nonisolated static let builtInInstructions = "You are Fritz, a helpful assistant."
    nonisolated static let instructionByteLimit = 16 * 1024

    private(set) var defaultInstructions = AppSettings.builtInInstructions
    private(set) var personalMemory: [PersonalMemoryEntry] = []
    private(set) var personalMemoryLoadError: String?
    var appearance = AppAppearance.system.rawValue { didSet { save(appearance, key: "appearance") } }
    var updateChannel = AppUpdateChannel.release.rawValue { didSet { save(updateChannel, key: "updateChannel") } }
    var selectedTab = FritzSettingsTab.general.rawValue { didSet { save(selectedTab, key: "settingsTab") } }
    var showsStatusBar = true { didSet { save(showsStatusBar, key: "showsStatusBar") } }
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
            updateChannel = try database.setting("updateChannel") ?? AppUpdateChannel.release.rawValue
            // Preserve the selected channel when upgrading from the Dev name.
            if updateChannel == "dev" {
                updateChannel = AppUpdateChannel.staging.rawValue
                try database.set(updateChannel, for: "updateChannel")
            }
            selectedTab = try database.setting("settingsTab") ?? FritzSettingsTab.general.rawValue
            showsStatusBar = try database.setting("showsStatusBar") ?? true
            harness = try database.setting("harness") ?? HarnessSettings()
            defaultInstructions = try database.setting("defaultInstructions") ?? Self.builtInInstructions
            quantizedKVCacheModelIDs = try database.setting("quantizedKVCacheModelIDs") ?? []
        } catch {
            canSave = false
            self.error = "Could not restore settings: \(error.localizedDescription)"
        }
        do {
            personalMemory = try database.setting("personalMemory") ?? []
        } catch {
            personalMemoryLoadError = "Could not load memory: \(error.localizedDescription)"
        }
    }

    func saveMemory(_ entry: PersonalMemoryEntry) throws {
        let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 1024 else {
            throw AgentFailure(message: "Enter a memory of up to 1 KB.")
        }
        var entries = personalMemory
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index].text = text
        } else {
            entries.append(PersonalMemoryEntry(id: entry.id, text: text))
        }
        guard entries.count <= 24, entries.reduce(0, { $0 + $1.text.utf8.count }) <= 4096 else {
            throw AgentFailure(message: "Memory can hold up to 24 entries totaling 4 KB. Shorten or delete an entry to make room.")
        }
        try replaceMemory(entries)
    }

    func deleteMemory(id: UUID) throws {
        try replaceMemory(personalMemory.filter { $0.id != id })
    }

    private func replaceMemory(_ entries: [PersonalMemoryEntry]) throws {
        if let personalMemoryLoadError { throw AgentFailure(message: personalMemoryLoadError) }
        try database.set(entries, for: "personalMemory")
        personalMemory = entries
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
