import AppKit
import Fritz

@MainActor
enum ChatResponseClipboard {
    private static var latestRequest: UUID?

    static func copy(
        _ message: ChatMessage,
        from repository: ProjectRepository,
        isStreaming: Bool = false,
        to pasteboard: NSPasteboard = .general
    ) async throws -> Bool {
        try Task.checkCancellation()
        let request = UUID()
        latestRequest = request
        let changeCount = pasteboard.changeCount

        var response = message.content
        if message.hasMoreBody {
            let saved = try await repository.fullBody(message.id)
            if !isStreaming || saved.utf8.count >= response.utf8.count {
                response = saved
            }
        }
        guard latestRequest == request, pasteboard.changeCount == changeCount else { return false }
        try Task.checkCancellation()
        guard !response.isEmpty else { throw AgentFailure(message: "The saved response is unavailable.") }
        pasteboard.clearContents()
        return pasteboard.setString(response, forType: .string)
    }
}
