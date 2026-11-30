import AppKit
import Foundation
import Fritz

@MainActor enum AppleMail {
    struct Message: Decodable {
        let sender: String
        let subject: String
        let date: String
        let excerpt: String
    }

    static func search(_ query: String) async throws -> [Message] {
        let encoded = String(decoding: try JSONEncoder().encode(query), as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        // The script has fixed commands. The search term is supplied as a JSON string literal via stdin.
        let script = """
        const mail = Application("com.apple.mail");
        const query = \(encoded);
        const since = new Date(Date.now() - 30 * 24 * 60 * 60 * 1000);
        const matching = mail.inbox.messages.whose({
            _and: [
                {dateReceived: {_greaterThan: since}},
                {_or: [{subject: {_contains: query}}, {sender: {_contains: query}}]}
            ]
        });
        const messages = Array.from(matching());
        const dates = Array.from(matching.dateReceived());
        const newest = dates.map((date, index) => ({date: new Date(date), index: index}))
            .sort((a, b) => b.date - a.date).slice(0, 8);
        const result = [];
        for (const match of newest) {
            const message = messages[match.index];
            result.push({
                sender: String(message.sender()).slice(0, 240),
                subject: String(message.subject()).slice(0, 240),
                date: match.date.toISOString(),
                excerpt: String(message.content()).slice(0, 500)
            });
        }
        JSON.stringify(result);
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-"]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
        try input.fileHandleForWriting.close()
        let deadline = ContinuousClock.now + .seconds(30)
        while process.isRunning, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        guard !process.isRunning, process.terminationStatus == 0 else {
            throw AgentFailure(message: "Could not read the Apple Mail inbox. Open Mail and allow Fritz under System Settings → Privacy & Security → Automation.")
        }
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        return try JSONDecoder().decode([Message].self, from: data)
    }

    static func openDraft(to: String, subject: String, body: String) async throws {
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.mail") else {
            throw AgentFailure(message: "Apple Mail is unavailable.")
        }
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = to
        components.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: body)]
        guard let url = components.url else { throw AgentFailure(message: "The email draft is invalid.") }
        try Task.checkCancellation()
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: application, configuration: .init())
    }
}
