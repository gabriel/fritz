import Foundation
import Fritz

/// Desktop catalog and approval metadata. Rust owns provider requests.
struct KeyedAPI: Identifiable, Sendable {
    enum Output: Sendable {
        case detection, translation, speech
    }

    let id: String
    let name: String
    let topic: String
    let documentation: String
    let output: Output

    var tool: DesktopIntegrations.Tool {
        switch output {
        case .detection: .apiDetectLanguage
        case .translation: .apiTranslate
        case .speech: .apiSpeech
        }
    }

    func request(text: String, target: String) -> [String: String] {
        switch output {
        case .detection: ["operation": "detect_language", "text": text]
        case .translation: ["operation": "translate", "service": id, "text": text, "target": target]
        case .speech: ["operation": "speech", "service": id, "text": text]
        }
    }

    static let all: [Self] = [
        .init(id: "deepgram", name: "Deepgram", topic: "Text to speech · Aura 2 Thalia",
              documentation: "https://developers.deepgram.com/reference/text-to-speech/speak-request", output: .speech),
        .init(id: "fish_audio", name: "Fish Audio", topic: "Text to speech · S3 Pro",
              documentation: "https://docs.fish.audio/features/text-to-speech", output: .speech),
        .init(id: "mistral_voxtral", name: "Mistral Voxtral", topic: "Text to speech · Voxtral Mini TTS · Jane",
              documentation: "https://docs.mistral.ai/studio/audio/text-to-speech/generate-speech", output: .speech),
        .init(id: "speechify", name: "Speechify", topic: "Text to speech · Simba 3.5 · Geffen",
              documentation: "https://docs.speechify.ai/build/api-reference/v1/audio/speech", output: .speech),
        .init(id: "cartesia", name: "Cartesia", topic: "Text to speech · Sonic 3.6",
              documentation: "https://docs.cartesia.ai/api-reference/tts/bytes", output: .speech),
        .init(id: "deepl_free", name: "DeepL Free", topic: "Translation with the Free API",
              documentation: "https://developers.deepl.com/docs/getting-started/quickstart", output: .translation),
        .init(id: "deepl_pro", name: "DeepL Pro", topic: "Translation with the Pro API",
              documentation: "https://developers.deepl.com/docs/getting-started/quickstart", output: .translation),
        .init(id: "google_translate", name: "Google Cloud Translation", topic: "Text translation",
              documentation: "https://cloud.google.com/translate/docs/reference/rest/v2/translate", output: .translation),
        .init(id: "detect_language", name: "Detect Language", topic: "Identify the language of a short sample",
              documentation: "https://detectlanguage.com/documentation/v3", output: .detection),
    ]
}

/// One cancellation scope per connection, including simultaneous requests using the same key.
@MainActor final class SpeechLanguageClient {
    enum Reply {
        case languages([[String: String]])
        case translation(String)
        case voices([ElevenLabs.Voice])
        case audio(Data)
    }

    private struct Frame: Decodable {
        struct Payload: Decodable {
            let translation: String?
            let languages: [[String: String]]?
            let voices: [ElevenLabs.Voice]?
            let audioBytes: Int?
        }
        let type: String
        let text: String?
        let result: Payload?
    }

    private let agent: AgentClient
    private var active: Set<String> = []

    init(agent: AgentClient) { self.agent = agent }

    func cancelAll() {
        for id in active { agent.cancel(id) }
        active.removeAll()
    }

    func run(_ request: [String: String], key: String) async throws -> Reply {
        let id = UUID().uuidString
        active.insert(id)
        defer {
            active.remove(id)
            if agent.hasPendingRequest(id) { agent.cancel(id) }
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let stream = agent.stream(method: "integrations.request", params: ["request": request, "key": key], id: id)
            var audio = Data()
            for try await line in stream {
                try Task.checkCancellation()
                guard active.contains(id) else { throw CancellationError() }
                let frame = try JSONDecoder().decode(Frame.self, from: line)
                if frame.type == "integration_audio", let chunk = frame.text,
                   chunk.utf8.count <= 65_536, let bytes = Data(base64Encoded: chunk),
                   audio.count + bytes.count <= 16 * 1_048_576 {
                    audio.append(bytes)
                    continue
                }
                guard frame.type == "result", let result = frame.result else { break }
                if let length = result.audioBytes, length == audio.count, length > 0 { return .audio(audio) }
                guard audio.isEmpty, result.audioBytes == nil else { break }
                if let text = result.translation { return .translation(text) }
                if let rows = result.languages { return .languages(rows) }
                if let voices = result.voices { return .voices(voices) }
                break
            }
            try Task.checkCancellation()
            throw AgentFailure(message: "Incomplete response from the Fritz agent. Do not retry automatically.")
        } onCancel: {
            Task { @MainActor [weak self] in
                if let self, self.active.contains(id) { self.agent.cancel(id) }
            }
        }
    }

    static func saveAudio(_ data: Data, kind: String, directory: URL) throws -> URL {
        let file = directory.appendingPathComponent("Fritz \(kind) \(UUID().uuidString).mp3")
        do { try data.write(to: file, options: .withoutOverwriting) }
        catch { throw AgentFailure(message: "Audio generated but could not be saved. Check Downloads access. Do not retry automatically.") }
        return file
    }
}
