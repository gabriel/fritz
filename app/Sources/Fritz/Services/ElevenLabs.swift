import Foundation
import Fritz
import Observation
import Security

@MainActor @Observable final class ElevenLabs {
    struct Voice: Codable, Identifiable, Equatable {
        let id: String
        let name: String
        enum CodingKeys: String, CodingKey { case id = "voice_id", name }
    }

    private struct Connection: Codable {
        let key: String
        var voice: Voice
        var enabled: Bool
    }

    private let service: String
    private let configuration: URLSessionConfiguration
    private var transport: APITransport
    private var connection: Connection?
    private(set) var revision = UUID()
    private(set) var voices: [Voice] = []
    private(set) var error: String?

    init(keychainService: String, configuration: URLSessionConfiguration) {
        service = keychainService + ".elevenlabs"
        self.configuration = configuration
        transport = APITransport(configuration: configuration)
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
        transport.session.invalidateAndCancel()
    }

    func disconnect() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AgentFailure(message: "Could not remove ElevenLabs from Keychain.")
        }
        stop()
        transport = APITransport(configuration: configuration)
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
        transport = APITransport(configuration: configuration)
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
        struct Page: Decodable { let voices: [Voice] }
        let current = revision
        guard let key = connection?.key ?? input?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty, key.utf8.count <= 512, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AgentFailure(message: "Enter a valid ElevenLabs API key.")
        }
        var request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v2/voices?page_size=100")!)
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        let data = try await transport.fetch(request, service: "ElevenLabs")
        try require(current)
        guard let page = try? JSONDecoder().decode(Page.self, from: data),
              let first = page.voices.first, page.voices.allSatisfy({
                  $0.id.wholeMatch(of: /[A-Za-z0-9_-]{1,128}/) != nil && !$0.name.isEmpty
              }) else {
            throw AgentFailure(message: "No usable voices returned. Check ElevenLabs voice access.")
        }
        if connection == nil {
            try save(Connection(key: key, voice: first, enabled: true))
        }
        voices = page.voices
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
            throw AgentFailure(message: "Enable ElevenLabs in Settings → APIs.")
        }
        let kind = effect ? "Sound Effect" : "Speech"
        let destination = effect ? "ElevenLabs" : "ElevenLabs · \(connection.voice.name)"
        guard await approve(.init(title: "Generate \(kind)?", destination: "\(destination) · Uses credits · Saves to Downloads",
                                  content: text, action: "Generate MP3")) else {
            throw AgentFailure(message: "Audio generation was declined. Do not retry.")
        }
        try require(revision)
        let path = effect ? "sound-generation" : "text-to-speech/\(connection.voice.id)"
        var request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/\(path)?output_format=mp3_44100_128")!)
        request.httpMethod = "POST"
        request.setValue(connection.key, forHTTPHeaderField: "xi-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = ["text": text]
        if !effect { body["model_id"] = "eleven_multilingual_v2" }
        request.httpBody = try JSONEncoder().encode(body)
        let data = try await transport.fetch(request, service: "ElevenLabs", audio: true)
        try require(revision)
        let file = directory.appendingPathComponent("Fritz \(kind) \(UUID().uuidString).mp3")
        do { try data.write(to: file, options: .withoutOverwriting) }
        catch { throw AgentFailure(message: "Audio generated but could not be saved. Check Downloads access. Do not retry automatically.") }
        return file
    }
}
