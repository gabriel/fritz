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

    func validatedName(among projects: [FritzProject]) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64, !trimmed.contains(where: \.isNewline) else {
            throw AgentFailure(message: "Enter a project name of 1 to 64 characters.")
        }
        guard !projects.contains(where: {
            $0.id != id && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }) else { throw AgentFailure(message: "A project with that name already exists.") }
        return trimmed
    }

    func validated(among projects: [FritzProject], creatingFolder: Bool) throws -> Self {
        var result = self
        result.name = try validatedName(among: projects)
        result.instructions = try AppSettings.validatedInstructions(instructions)
        if let folder {
            if creatingFolder {
                let expected = Self.defaultFolder(name: result.name)
                guard folder == expected else { throw AgentFailure(message: "Check the suggested folder.") }
                try FileManager.default.createDirectory(at: expected.deletingLastPathComponent(), withIntermediateDirectories: true)
                do {
                    try FileManager.default.createDirectory(at: expected, withIntermediateDirectories: false)
                } catch CocoaError.fileWriteFileExists {
                    throw AgentFailure(message: "This folder already exists. Choose it explicitly or change the name.")
                }
            }
            guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw AgentFailure(message: "Choose an available directory or select No Directory.")
            }
            result.folder = folder.resolvingSymlinksInPath().standardizedFileURL
        }
        return result
    }
}
