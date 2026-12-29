import Foundation
import Fritz

/// A workspace copy of a bundled or imported skill.
/// A skill name is a catalog key, never a path supplied by a model.
struct ChatSkill: Codable, Equatable, Identifiable, Sendable {
    let name: String
    let description: String
    let instructions: String
    var enabled = false
    var id: String { name }

    static let maximumCount = 32
    static let morningBriefing = ChatSkill(
        name: "morning-briefing",
        description: "Prepare a morning briefing from the day's calendar and incomplete reminders.",
        instructions: """
        Check today's events and incomplete reminders using available tools. Start with the next commitment, then list conflicts and time-sensitive reminders. Cite calendar events and distinguish suggestions from scheduled commitments. Mention any unavailable sources. Keep the briefing short and read-only.
        """)

    static let orchestrationName = "orchestration"

    static let orchestration = Result { try bundled(named: orchestrationName) }

    /// Use the same format and limits as an imported skill.
    static func bundled(named name: String) throws -> Self {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "SKILL", withExtension: "md",
                                   subdirectory: "Skills/\(name)") else {
            throw AgentFailure(message: "The \(name) skill is missing from Fritz. Reinstall the app.")
        }
        let skill = try read(url)
        guard skill.name == name else {
            throw AgentFailure(message: "The bundled \(name) skill has the wrong name.")
        }
        return skill
    }

    /// Import a SKILL.md, a single skill folder or a collection of immediate child folders.
    @concurrent static func discover(in url: URL) async throws -> [Self] {
        guard url.isFileURL else { throw AgentFailure(message: "Choose a local skill file or folder.") }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let root = url.standardizedFileURL
        let selection = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard selection.isSymbolicLink != true else {
            throw AgentFailure(message: "Choose the original skill file or folder.")
        }
        guard selection.isDirectory == true else { return [try read(root)] }
        let manager = FileManager.default
        let single = root.appendingPathComponent("SKILL.md")
        if manager.fileExists(atPath: single.path) { return [try read(single)] }

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let children = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys),
                                                       options: [.skipsHiddenFiles])
        var skills: [Self] = []
        for child in children {
            try Task.checkCancellation()
            let values = try child.resourceValues(forKeys: keys)
            guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
            let file = child.appendingPathComponent("SKILL.md")
            guard manager.fileExists(atPath: file.path) else { continue }
            guard skills.count < maximumCount else {
                throw AgentFailure(message: "Choose a collection of up to \(maximumCount) skills.")
            }
            skills.append(try read(file))
        }
        guard !skills.isEmpty else {
            throw AgentFailure(message: "No SKILL.md found in this folder or its immediate subfolders.")
        }
        return skills
    }

    private static func read(_ file: URL) throws -> Self {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard file.lastPathComponent == "SKILL.md", values.isRegularFile == true, values.isSymbolicLink != true else {
            throw AgentFailure(message: "Choose a regular SKILL.md file.")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 32 * 1024 + 1) ?? Data()
        let folder = file.deletingLastPathComponent().lastPathComponent
        guard data.count <= 32 * 1024, let text = String(data: data, encoding: .utf8),
              !text.unicodeScalars.contains(where: { $0.value < 32 && ![9, 10, 13].contains($0.value) }) else {
            throw AgentFailure(message: "\(folder)/SKILL.md must be UTF-8 text up to 32 KiB.")
        }
        do { return try parse(text) }
        catch { throw AgentFailure(message: "\(folder)/SKILL.md — \(error.localizedDescription)") }
    }

    /// Read only the portable name and description fields. Other metadata has no effect on Fritz.
    private static func parse(_ text: String) throws -> Self {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else {
            throw AgentFailure(message: "Enclose the name and description in --- lines.")
        }
        let header = lines[1..<end]
        func field(_ key: String) throws -> String {
            let matches = header.indices.filter { header[$0].hasPrefix(key + ":") }
            guard matches.count == 1, let index = matches.first else {
                throw AgentFailure(message: "Include exactly one \(key) field.")
            }
            var value = header[index].dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces)
            if [">", ">-", "|", "|-"].contains(value) {
                value = header[(index + 1)...].prefix { $0.hasPrefix(" ") || $0.isEmpty }
                    .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
                    .trimmingCharacters(in: .whitespaces)
            } else if value.first == "\"" || value.first == "'" {
                guard value.count >= 2, value.first == value.last else {
                    throw AgentFailure(message: "Close the quoted \(key) on the same line.")
                }
                value = String(value.dropFirst().dropLast())
            }
            return value
        }
        let name = try field("name")
        guard name.utf8.count <= 64, name.wholeMatch(of: /[a-z0-9]+(?:-[a-z0-9]+)*/) != nil else {
            throw AgentFailure(message: "Use up to 64 lowercase letters, digits and single separating hyphens for the name.")
        }
        let description = try field("description")
        let body = lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !description.trimmingCharacters(in: .whitespaces).isEmpty, description.utf8.count <= 1024,
              !body.isEmpty else {
            throw AgentFailure(message: "Include a description up to 1 KiB and instructions after the header.")
        }
        return Self(name: name, description: description, instructions: body)
    }
}
