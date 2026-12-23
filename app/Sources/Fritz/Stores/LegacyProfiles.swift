import AppKit
import Fritz
import Observation

/// Keep existing installations on their original data and credential namespaces.
struct DataProfile: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let name: String

    static let primary = Self(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)), name: "Default")
    var isPrimary: Bool { id == Self.primary.id }

    func directory(in root: URL) -> URL {
        isPrimary ? root : root.appending(path: "Workspaces/\(id.uuidString)", directoryHint: .isDirectory)
    }

    var keychainService: String {
        if isPrimary {
            return Bundle.main.object(forInfoDictionaryKey: "FritzKeychainService") as? String
                ?? "dev.fritz.provider-credentials"
        }
        // Stay inside the Rust host's validated service prefix and length limit.
        return "dev.fritz.provider-credentials.workspace.\(id.uuidString)"
    }

    // Linked devices and bot polling must have a single owning workspace.
    var sessionKeychainService: String {
        guard isPrimary else { return keychainService }
        return Bundle.main.object(forInfoDictionaryKey: "FritzSessionKeychainService") as? String ?? keychainService
    }

    var preferencesSuite: String? {
        isPrimary ? Bundle.main.object(forInfoDictionaryKey: "FritzPreferencesSuite") as? String
            : "dev.fritz.workspace.\(id.uuidString)"
    }

    func scopedService(_ base: String?) -> String? {
        guard !isPrimary else { return base }
        return base.map { $0 + "." + id.uuidString }
    }

    func environment(in root: URL, configurationRoot: URL? = nil) -> [String: String] {
        var result = ProcessInfo.processInfo.environment
        let workspace = directory(in: root)
        let configuration = isPrimary ? configurationRoot ?? workspace : workspace
        result["FRITZ_DATA_DIR"] = configuration.path
        result["FRITZ_WORKSPACE_DIR"] = workspace.path
        result["FRITZ_SESSION_KEYCHAIN_SERVICE"] = sessionKeychainService
        result["FRITZ_KEYCHAIN_SERVICE"] = keychainService
        if !isPrimary {
            result["FRITZ_MODELS_DIR"] = directory(in: root).appending(path: "Models").path
        } else if result["FRITZ_MODELS_DIR"] == nil,
                  let path = Bundle.main.object(forInfoDictionaryKey: "FritzModelsDirectory") as? String {
            result["FRITZ_MODELS_DIR"] = NSString(string: path).expandingTildeInPath
        }
        return result
    }
}

@MainActor @Observable final class LegacyProfiles {
    private struct Index: Codable, Equatable {
        var enabled = false
        var additional: [DataProfile] = []
        var selected = DataProfile.primary.id
        var all: [DataProfile] { [.primary] + additional }
    }

    private let file: URL
    private var index: Index
    // Immutable for the lifetime of the process, including its shutdown callbacks.
    let current: DataProfile
    var all: [DataProfile] { index.all }
    var switching: Bool { index.selected != current.id }

    static let shared: LegacyProfiles = {
        do { return try LegacyProfiles(root: FritzPaths.root) }
        catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Couldn’t Open Saved Data"
            alert.runModal()
            exit(EXIT_FAILURE)
        }
    }()

    init(root: URL) throws {
        file = root.appending(path: "Workspaces/index.json")
        let saved: Index
        do { saved = try JSONDecoder().decode(Index.self, from: Data(contentsOf: file)) }
        catch CocoaError.fileReadNoSuchFile { saved = Index() }
        guard let active = saved.all.first(where: { $0.id == saved.selected }),
              saved.enabled || active.isPrimary,
              Set(saved.all.map(\.id)).count == saved.all.count else {
            throw AgentFailure(message: "The saved profile list is invalid. Check \(file.path).")
        }
        current = active
        index = saved
    }

    func select(_ id: UUID) throws {
        guard all.contains(where: { $0.id == id }) else {
            throw AgentFailure(message: "This data profile is unavailable.")
        }
        var next = index
        next.enabled = true
        next.selected = id
        try save(next)
    }

    private func save(_ next: Index) throws {
        guard !switching else { throw AgentFailure(message: "Fritz is switching profiles.") }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
        index = next
    }

    func perform(_ change: () throws -> Void) {
        do {
            try change()
            if switching { NSApp.terminate(nil) }
        } catch { NSApp.presentError(error) }
    }

    /// Called after chat persistence, browser shutdown, integration stop and agent teardown.
    func reopenIfNeeded() {
        guard switching else { return }
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var arguments = ["-n", "-F"]
        for key in ["FRITZ_DATA_DIR", "FRITZ_MODELS_DIR"] {
            if let value = ProcessInfo.processInfo.environment[key] {
                arguments += ["--env", "\(key)=\(value)"]
            }
        }
        launcher.arguments = arguments + [Bundle.main.bundlePath]
        do { try launcher.run() }
        catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Open Fritz again to finish switching profiles."
            alert.runModal()
        }
    }
}
