import Foundation
import Fritz

struct FritzProject: Identifiable, Equatable, Sendable {
    struct Configuration: Codable, Equatable, Sendable {
        var orchestration = OrchestrationSetup(skill: true)
    }

    var id = UUID()
    var name = ""
    var folder: URL?
    var instructions = ""
    var configuration = Configuration()

    static func defaultFolder(name: String) -> URL {
        let root = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Documents/Fritz", directoryHint: .isDirectory)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return root }
        let component = name.replacingOccurrences(of: #"[\s/\\:<>"|?*\p{Cc}]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return root.appending(component: component.isEmpty ? "Project" : component, directoryHint: .isDirectory)
    }

    private func validatedName(among projects: [FritzProject]) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64, !trimmed.contains(where: \.isNewline) else {
            throw AgentFailure(message: "Enter a project name of 1 to 64 characters.")
        }
        guard !projects.contains(where: {
            $0.id != id && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }) else { throw AgentFailure(message: "A project with that name already exists.") }
        return trimmed
    }

    struct FolderError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    enum FolderMode {
        case existing, checkDefault, createDefault

        func prepare(_ folder: URL) throws {
            let files = FileManager.default
            var directory: ObjCBool = false
            if files.fileExists(atPath: folder.path, isDirectory: &directory) {
                guard directory.boolValue, files.isReadableFile(atPath: folder.path),
                      files.isExecutableFile(atPath: folder.path) else {
                    throw FolderError(message: "Choose an accessible directory or select No Directory.")
                }
                return
            }
            switch self {
            case .existing:
                throw FolderError(message: "This folder is unavailable. Choose another directory or select No Directory.")
            case .checkDefault:
                // Continue must not leave a directory behind if setup is cancelled.
                var parent = folder
                repeat {
                    // A broken link occupies the path even though fileExists returns false.
                    guard parent.path != "/", (try? files.destinationOfSymbolicLink(atPath: parent.path)) == nil else {
                        throw FolderError(message: "This path is unavailable. Choose another directory or select No Directory.")
                    }
                    parent.deleteLastPathComponent()
                } while !files.fileExists(atPath: parent.path, isDirectory: &directory)
                guard directory.boolValue, files.isWritableFile(atPath: parent.path),
                      files.isExecutableFile(atPath: parent.path) else {
                    throw FolderError(message: "Fritz can’t create this folder. Choose another directory or select No Directory.")
                }
            case .createDefault:
                do {
                    try files.createDirectory(at: folder, withIntermediateDirectories: true)
                } catch {
                    throw FolderError(message: error.localizedDescription)
                }
            }
        }
    }

    @concurrent func checkedForSetup(among projects: [Self], suggested: Bool) async throws -> Self {
        try validated(among: projects, folderMode: suggested ? .checkDefault : .existing)
    }

    func validated(among projects: [Self], folderMode: FolderMode) throws -> Self {
        var result = self
        result.name = try validatedName(among: projects)
        result.instructions = try AppSettings.validatedInstructions(instructions)
        if let folder {
            if folderMode != .existing, folder != Self.defaultFolder(name: result.name) {
                throw FolderError(message: "Check the suggested folder.")
            }
            let resolved = folder.resolvingSymlinksInPath().standardizedFileURL
            guard !projects.contains(where: { $0.id != id && $0.folder?.path == resolved.path }) else {
                throw FolderError(message: "Another project uses this folder. Choose a different folder.")
            }
            try folderMode.prepare(folder)
            result.folder = resolved
        }
        return result
    }
}
