import Foundation
import Fritz
import Observation
import Security

private final class TelegramRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor @Observable final class TelegramChannel: MessagingChannel {
    private struct Connection: Codable {
        let token: String
        let chatID: Int64
        let name: String
        let revision: String
        var remoteEnabled: Bool
    }

    private struct Response<T: Decodable>: Decodable {
        let ok: Bool
        let result: T?
    }

    private struct Bot: Decodable { let username: String? }
    private struct Chat: Decodable { let id: Int64; let type: String; let first_name: String? }
    private struct Sender: Decodable { let id: Int64; let is_bot: Bool }
    private struct Message: Decodable {
        let chat: Chat
        let from: Sender?
        let date: TimeInterval
        let text: String?
    }
    private struct Update: Decodable { let update_id: Int64; let message: Message? }

    private var connection: Connection?
    private(set) var error: String?
    private(set) var pairingCommand: String?
    private(set) var pairingBot: String?
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var execution: Task<Void, Never>?
    @ObservationIgnored private var executionID: UUID?
    @ObservationIgnored private var reply: ChannelReply?
    private let session: URLSession
    private let keychainService: String

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 25
        session = URLSession(configuration: config, delegate: TelegramRedirectPolicy(), delegateQueue: nil)
        let namespace = LegacyProfiles.shared.current.keychainService
        keychainService = namespace + ".telegram"
    }

    var connected: Bool { connection != nil }
    var connectedName: String? { connection?.name }
    var remoteEnabled: Bool { connection?.remoteEnabled == true }

    func start(reply: @escaping ChannelReply) {
        self.reply = reply
        do {
            connection = try load()
            restartPolling()
        } catch { self.error = error.localizedDescription }
    }

    func stop() {
        stopPolling()
        reply = nil
    }

    func connect(token: String) async throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = token.split(separator: ":", omittingEmptySubsequences: false)
        guard token.utf8.count <= 128, parts.count == 2, Int64(parts[0]) != nil,
              !parts[1].isEmpty, parts[1].utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
              }) else {
            throw AgentFailure(message: "Enter the token from Telegram’s BotFather.")
        }
        let bot: Bot = try await request("getMe", token: token)
        guard let username = bot.username else {
            throw AgentFailure(message: "Telegram did not return a bot username.")
        }
        let command = "/start " + UUID().uuidString.lowercased()
        pairingBot = username
        pairingCommand = command
        defer {
            pairingBot = nil
            pairingCommand = nil
        }
        let deadline = ContinuousClock.now + .seconds(120)
        var offset: Int64 = 0
        while ContinuousClock.now < deadline {
            let updates = try await receiveUpdates(token: token, offset: offset)
            try Task.checkCancellation()
            for update in updates {
                offset = max(offset, update.update_id + 1)
                guard let message = update.message, message.text == command,
                      let sender = message.from, !sender.is_bot,
                      message.chat.type == "private", message.chat.id == sender.id else { continue }
                let name = message.chat.first_name.map { "\($0) via @\(username)" } ?? "@\(username)"
                let next = Connection(token: token, chatID: message.chat.id, name: name,
                                      revision: UUID().uuidString, remoteEnabled: false)
                try save(next)
                connection = next
                error = nil
                return
            }
        }
        throw AgentFailure(message: "Telegram pairing expired. Start a new connection to get a new code.")
    }

    func disconnect() throws {
        let result = SecItemDelete(keychainQuery as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else {
            throw AgentFailure(message: "Could not remove Telegram from Fritz’s Keychain.")
        }
        connection = nil
        error = nil
        restartPolling()
    }

    func setRemoteEnabled(_ enabled: Bool) throws {
        guard var next = connection else { return }
        next.remoteEnabled = enabled
        try save(next)
        connection = next
        error = nil
        restartPolling()
    }

    func destinations() async throws -> [ChannelDestination] {
        guard let connection else { return [] }
        return [ChannelDestination(id: String(connection.chatID), name: connection.name,
                                   revision: connection.revision, read: false, write: true)]
    }

    func send(_ text: String, to destination: ChannelDestination) async throws {
        guard let connection, connection.revision == destination.revision,
              String(connection.chatID) == destination.id else {
            throw AgentFailure(message: "The Telegram destination changed. Review the message again.")
        }
        try await deliver(text, connection: connection)
    }

    private func deliver(_ text: String, connection: Connection) async throws {
        try Task.checkCancellation()
        let _: Message = try await request("sendMessage", token: connection.token,
                                           body: ["chat_id": connection.chatID, "text": text])
    }

    private func stopPolling() {
        polling?.cancel()
        polling = nil
        execution?.cancel()
        execution = nil
        executionID = nil
    }

    private func restartPolling() {
        stopPolling()
        guard let connection, connection.remoteEnabled, let reply else { return }
        let since = Date().timeIntervalSince1970.rounded(.down)
        polling = Task { [weak self] in
            var offset: Int64 = 0
            while !Task.isCancelled, let self {
                do {
                    let updates = try await receiveUpdates(token: connection.token, offset: offset)
                    try Task.checkCancellation()
                    error = nil
                    for update in updates {
                        offset = max(offset, update.update_id + 1)
                        guard let message = update.message, message.chat.type == "private",
                              message.chat.id == connection.chatID,
                              let sender = message.from, sender.id == connection.chatID, !sender.is_bot,
                              message.date > since, abs(Date().timeIntervalSince1970 - message.date) < 300,
                              let text = message.text else { continue }
                        let parts = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                        guard parts.first == "/fritz" else { continue }
                        let prompt = parts.dropFirst().first.map(String.init) ?? "help"
                        if prompt == "cancel" {
                            execution?.cancel()
                            execution = nil
                            executionID = nil
                        }
                        guard execution == nil else { continue }
                        run(prompt, connection: connection, reply: reply)
                    }
                } catch is CancellationError { return } catch {
                    guard !Task.isCancelled else { return }
                    self.error = error.localizedDescription
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                }
            }
        }
    }

    private func run(_ prompt: String, connection: Connection, reply: @escaping ChannelReply) {
        let id = UUID()
        executionID = id
        execution = Task { [weak self] in
            guard let self else { return }
            defer {
                if executionID == id {
                    execution = nil
                    executionID = nil
                }
            }
            let response: String
            do { response = try await reply(prompt) }
            catch is CancellationError { return }
            catch { response = error.localizedDescription }
            guard !Task.isCancelled, executionID == id,
                  self.connection?.revision == connection.revision, self.connection?.remoteEnabled == true else { return }
            do { try await deliver(String(response.unicodeScalars.prefix(4096)), connection: connection) }
            catch is CancellationError {} catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func receiveUpdates(token: String, offset: Int64) async throws -> [Update] {
        try await request("getUpdates", token: token, body: [
            "offset": offset, "limit": 20, "timeout": 12, "allowed_updates": ["message"],
        ])
    }

    private func request<T: Decodable>(_ method: String, token: String, body: [String: Any] = [:]) async throws -> T {
        guard let base = URL(string: "https://api.telegram.org") else {
            throw AgentFailure(message: "The Telegram endpoint is unavailable.")
        }
        let url = base.appending(path: "bot" + token, directoryHint: .notDirectory)
            .appending(path: method, directoryHint: .notDirectory)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 1_000_000,
                  let envelope = try? JSONDecoder().decode(Response<T>.self, from: data),
                  envelope.ok, let value = envelope.result else {
                throw AgentFailure(message: "Telegram rejected the request. Check the bot token and make sure the bot has no webhook or other app polling it.")
            }
            return value
        } catch {
            try Task.checkCancellation()
            if let failure = error as? AgentFailure { throw failure }
            let message = method == "sendMessage" ? "Telegram delivery is uncertain. Check the chat before trying again."
                : "Could not reach Telegram. Check your connection and try again."
            throw AgentFailure(message: message)
        }
    }

    private var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService,
         kSecAttrAccount as String: "connection-v1"]
    }

    private func load() throws -> Connection? {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let connection = try? JSONDecoder().decode(Connection.self, from: data) else {
            throw AgentFailure(message: "Could not read Telegram from Fritz’s Keychain.")
        }
        return connection
    }

    private func save(_ connection: Connection) throws {
        let values = [kSecValueData as String: try JSONEncoder().encode(connection)]
        let updated = SecItemUpdate(keychainQuery as CFDictionary, values as CFDictionary)
        let status = updated == errSecItemNotFound
            ? SecItemAdd(keychainQuery.merging(values) { _, value in value } as CFDictionary, nil) : updated
        guard status == errSecSuccess else {
            throw AgentFailure(message: "Could not save Telegram in Fritz’s Keychain.")
        }
    }
}
