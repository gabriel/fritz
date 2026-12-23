import Foundation
import Fritz

/// Each service owns one fixed operation. Chat supplies values, never request structure or credentials.
struct KeyedAPI: Identifiable, Sendable {
    enum Auth: Sendable {
        case header(String)
        case authorization(String)
    }

    enum Input: Sendable {
        case json(@Sendable (String) -> [String: Any])
        case form
        case deepL, googleTranslate
    }

    enum Output: Sendable {
        case detection
        case translation(String)
        case mp3
        case encodedMP3
    }

    let id: String
    let name: String
    let topic: String
    let endpoint: String
    let documentation: String
    let auth: Auth
    let headers: [String: String]
    let input: Input
    let output: Output

    private init(_ id: String, _ name: String, _ topic: String,
                 _ endpoint: String, _ documentation: String, auth: Auth = .authorization("Bearer"),
                 headers: [String: String] = [:], input: Input, output: Output) {
        self.id = id
        self.name = name
        self.topic = topic
        self.endpoint = endpoint
        self.documentation = documentation
        self.auth = auth
        self.headers = headers
        self.input = input
        self.output = output
    }

    var tool: DesktopIntegrations.Tool {
        switch output {
        case .detection: .apiDetectLanguage
        case .translation: .apiTranslate
        case .mp3, .encodedMP3: .apiSpeech
        }
    }

    static let all: [Self] = [
        .init("deepgram", "Deepgram", "Text to speech · Aura 2 Thalia",
              "https://api.deepgram.com/v1/speak?model=aura-2-thalia-en&encoding=mp3",
              "https://developers.deepgram.com/reference/text-to-speech/speak-request", auth: .authorization("Token"),
              input: .json { ["text": $0] }, output: .mp3),
        .init("fish_audio", "Fish Audio", "Text to speech · S3 Pro",
              "https://api.fish.audio/v1/tts", "https://docs.fish.audio/features/text-to-speech",
              headers: ["model": "s3-pro"], input: .json { ["text": $0, "format": "mp3"] }, output: .mp3),
        .init("mistral_voxtral", "Mistral Voxtral", "Text to speech · Voxtral Mini TTS · Jane",
              "https://api.mistral.ai/v1/audio/speech", "https://docs.mistral.ai/studio/audio/text-to-speech/generate-speech",
              input: .json { ["model": "voxtral-mini-tts-3-0", "input": $0, "voice_id": "gb_jane_neutral",
                              "response_format": "mp3"] }, output: .encodedMP3),
        .init("speechify", "Speechify", "Text to speech · Simba 3.5 · Geffen",
              "https://api.speechify.ai/v1/audio/speech", "https://docs.speechify.ai/build/api-reference/v1/audio/speech",
              input: .json { ["input": $0, "model": "simba-3.5", "voice_id": "geffen_32", "audio_format": "mp3"] },
              output: .encodedMP3),
        .init("cartesia", "Cartesia", "Text to speech · Sonic 3.6",
              "https://api.cartesia.ai/tts/bytes", "https://docs.cartesia.ai/api-reference/tts/bytes",
              headers: ["Cartesia-Version": "2026-08-14"],
              input: .json { ["model_id": "sonic-3.6", "transcript": $0, "voice": "db6b0ed5-d5d3-463d-ae85-518a07d3c2b4",
                              "output_format": ["container": "mp3", "sample_rate": 44100, "bit_rate": 128000]] },
              output: .mp3),
        .init("deepl_free", "DeepL Free", "Translation with the Free API",
              "https://api-free.deepl.com/v2/translate", "https://developers.deepl.com/docs/getting-started/quickstart",
              auth: .authorization("DeepL-Auth-Key"), input: .deepL, output: .translation("translations.0.text")),
        .init("deepl_pro", "DeepL Pro", "Translation with the Pro API",
              "https://api.deepl.com/v2/translate", "https://developers.deepl.com/docs/getting-started/quickstart",
              auth: .authorization("DeepL-Auth-Key"), input: .deepL, output: .translation("translations.0.text")),
        .init("google_translate", "Google Cloud Translation", "Text translation",
              "https://translation.googleapis.com/language/translate/v2", "https://cloud.google.com/translate/docs/reference/rest/v2/translate",
              auth: .header("X-Goog-Api-Key"), input: .googleTranslate, output: .translation("data.translations.0.translatedText")),
        .init("detect_language", "Detect Language", "Identify the language of a short sample",
              "https://ws.detectlanguage.com/v3/detect", "https://detectlanguage.com/documentation/v3",
              input: .form,
              output: .detection),
    ]
}

extension KeyedAPI {
    enum Reply: Sendable {
        case languages([[String: String]])
        case translation(String)
        case audio(Data)
    }

    private func request(_ text: String, target: String, key: String) throws -> URLRequest {
        guard let url = URL(string: endpoint), url.scheme == "https", url.host != nil else {
            throw AgentFailure(message: "Invalid model endpoint.")
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        func post(_ body: [String: Any]) throws {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        switch input {
        case .form:
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var form = URLComponents()
            form.queryItems = [URLQueryItem(name: "q", value: text)]
            request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        case .json(let make): try post(make(text))
        case .deepL: try post(["text": [text], "target_lang": target.uppercased()])
        case .googleTranslate: try post(["q": text, "target": target, "format": "text"])
        }
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        if case .mp3 = output { request.setValue("audio/mpeg", forHTTPHeaderField: "Accept") }
        switch auth {
        case .header(let field): request.setValue(key, forHTTPHeaderField: field)
        case .authorization(let scheme): request.setValue("\(scheme) \(key)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    func run(_ text: String, target: String, key: String, using transport: APITransport) async throws -> Reply {
        let request = try request(text, target: target, key: key)
        let response: APITransport.Response = switch output {
        case .mp3: .mp3
        case .encodedMP3: .encodedMP3
        default: .json
        }
        let data = try await transport.fetch(request, service: name, response: response)
        if response == .mp3 { return .audio(data) }
        let invalid = AgentFailure(message: "\(name) returned an unexpected response. Check the key, permissions and input.")
        guard let root = try? JSONSerialization.jsonObject(with: data) else { throw invalid }
        let object = root as? [String: Any]
        guard object?["error"] == nil, object?["ok"] as? Bool != false,
              object?["success"] as? Bool != false else { throw invalid }
        if let errors = object?["errors"] as? [String: Any], !errors.isEmpty { throw invalid }
        if let errors = object?["errors"] as? [Any], !errors.isEmpty { throw invalid }
        switch output {
        case .detection:
            guard let rows = root as? [[String: Any]] else { throw invalid }
            return .languages(try rows.prefix(5).map { row in
                guard let language = row["language"] as? String, !language.isEmpty,
                      language.utf8.count <= 64, !language.contains(key) else { throw invalid }
                var result = ["language": language]
                if let score = row["score"] as? NSNumber {
                    guard !score.stringValue.contains(key) else { throw invalid }
                    result["score"] = score.stringValue
                }
                return result
            })
        case .translation(let path):
            let value = path.split(separator: ".").reduce(root as Any?) { value, part in
                if part == "0" { return (value as? [Any])?.first }
                return (value as? [String: Any])?[String(part)]
            }
            guard let result = value as? String, !result.isEmpty,
                  result.utf8.count <= 16_384, !result.contains(key) else { throw invalid }
            return .translation(result)
        case .encodedMP3:
            guard let encoded = object?["audio_data"] as? String,
                  let bytes = Data(base64Encoded: encoded), bytes.count <= 16 * 1_048_576,
                  APITransport.isMP3(bytes) else { throw invalid }
            return .audio(bytes)
        case .mp3: throw invalid
        }
    }
}
