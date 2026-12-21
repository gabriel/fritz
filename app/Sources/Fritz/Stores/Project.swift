import Foundation
import Fritz

struct FritzProject: Identifiable, Equatable, Sendable {
    struct Configuration: Codable, Equatable, Sendable {
        var orchestration = OrchestrationSetup()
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

    func validated(creatingFolder: Bool) throws -> Self {
        var result = self
        result.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.name.isEmpty, result.name.count <= 64, !result.name.contains(where: \.isNewline) else {
            throw AgentFailure(message: "Enter a project name of 1 to 64 characters.")
        }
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
                throw AgentFailure(message: "Choose an available folder or turn off Project Folder.")
            }
            result.folder = folder.resolvingSymlinksInPath().standardizedFileURL
        }
        return result
    }
}
