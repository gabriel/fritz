import Foundation
import Fritz
import Observation
import Security

@MainActor @Observable final class ElevenLabs {
    struct Voice: Codable, Identifiable, Equatable {
        let id: String
        let name: String
        let isPremade: Bool?
        enum CodingKeys: String, CodingKey { case id = "voice_id", name, isPremade = "is_premade" }
    }

    private struct Connection: Codable {
        let key: String
        var voice: Voice
        var enabled: Bool
    }

    private let service: String
    private let transport: SpeechLanguageClient
    private var connection: Connection?
    private(set) var revision = UUID()
    private(set) var voices: [Voice] = []
    private(set) var error: String?

    init(keychainService: String, agent: AgentClient) {
        service = keychainService + ".elevenlabs"
        transport = SpeechLanguageClient(agent: agent)
    }

    var voice: Voice? { connection?.voice }
    var enabled: Bool { connection?.enabled == true }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "connection-v1"]
    }

    func start() {
        var read = query
        read[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &item)
        guard status != errSecItemNotFound else { return }
        guard status == errSecSuccess, let data = item as? Data,
              let saved = try? JSONDecoder().decode(Connection.self, from: data) else {
            error = "Could not read ElevenLabs access. Check Fritz’s Keychain permissions."
            return
        }
        connection = saved
        voices = [saved.voice]
    }

    func stop() {
        revision = UUID()
        transport.cancelAll()
    }

    func disconnect() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AgentFailure(message: "Could not remove ElevenLabs from Keychain.")
        }
        stop()
        connection = nil
        voices = []
        error = nil
    }

    private func save(_ next: Connection) throws {
        let values = [kSecValueData as String: try JSONEncoder().encode(next)]
        let status = connection == nil
            ? SecItemAdd(query.merging(values) { _, value in value } as CFDictionary, nil)
            : SecItemUpdate(query as CFDictionary, values as CFDictionary)
        guard status == errSecSuccess else {
            throw AgentFailure(message: "Could not save ElevenLabs access in Keychain.")
        }
        stop()
        connection = next
    }

    func set(enabled: Bool) throws {
        guard var next = connection else { return }
        next.enabled = enabled
        try save(next)
    }

    func select(_ id: String) throws {
        guard var next = connection, let choice = voices.first(where: { $0.id == id }) else { return }
        next.voice = choice
        try save(next)
    }

    func loadVoices(key input: String? = nil) async throws {
        let current = revision
        guard let key = connection?.key ?? input?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty, key.utf8.count <= 512, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AgentFailure(message: "Enter a valid ElevenLabs API key.")
        }
        guard case .voices(let loaded) = try await transport.run(["operation": "elevenlabs_voices"], key: key),
              let first = loaded.first else {
            throw AgentFailure(message: "No usable voices returned. Check ElevenLabs voice access.")
        }
        try require(current)
        if connection == nil {
            // Discovery can include cloned voices the account cannot synthesize.
            let initial = loaded.first { $0.isPremade == true } ?? first
            try save(Connection(key: key, voice: initial, enabled: true))
        }
        voices = loaded
        if let voice, !voices.contains(where: { $0.id == voice.id }) { voices.insert(voice, at: 0) }
    }

    private func require(_ expected: UUID) throws {
        try Task.checkCancellation()
        guard expected == revision else {
            throw AgentFailure(message: "ElevenLabs access changed. Start a new turn.")
        }
    }

    func generate(text: String, effect: Bool, revision: UUID, directory: URL,
                  approve: @MainActor (IntegrationApproval) async -> Bool) async throws -> URL {
        try require(revision)
        guard let connection, enabled else {
            throw AgentFailure(message: "Enable ElevenLabs in Remote Models.")
        }
        let kind = effect ? "Sound Effect" : "Speech"
        let destination = effect ? "ElevenLabs" : "ElevenLabs · \(connection.voice.name)"
        guard await approve(.init(title: "Generate \(kind)?", destination: "\(destination) · Uses credits · Saves to Downloads",
                                  content: text, action: "Generate MP3")) else {
            throw AgentFailure(message: "Audio generation was declined. Do not retry.")
        }
        try require(revision)
        let request = effect
            ? ["operation": "elevenlabs_sound_effect", "text": text]
            : ["operation": "elevenlabs_speech", "voice": connection.voice.id, "text": text]
        guard case .audio(let data) = try await transport.run(request, key: connection.key) else {
            throw AgentFailure(message: "Missing audio from ElevenLabs.")
        }
        try require(revision)
        return try SpeechLanguageClient.saveAudio(data, kind: kind, directory: directory)
    }
}
