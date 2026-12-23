import Foundation
import Fritz
import Observation
import Security

@MainActor @Observable final class APIConnections {
    struct Grant {
        let revision: UUID
        let tool: DesktopIntegrations.Tool
    }

    private let namespace: String
    private let agent: AgentClient
    private var transports: [String: SpeechLanguageClient] = [:]
    private(set) var grants: [String: Grant] = [:]
    private(set) var saved: Set<String> = []
    private(set) var error: String?

    init(keychainService: String, agent: AgentClient) {
        namespace = keychainService + ".api-keys"
        self.agent = agent
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: namespace]
    }

    private func item(_ api: KeyedAPI) -> [String: Any] {
        var item = query
        item[kSecAttrAccount as String] = api.id
        return item
    }

    // Load only account names and pause flags. Read a single secret after the user approves the call.
    func start() {
        stop()
        saved = []
        error = nil
        var read = query
        read[kSecReturnAttributes as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        guard status != errSecItemNotFound else { return }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            error = "Could not load API keys. Check Fritz’s Keychain permissions."
            return
        }
        for item in items {
            guard let id = item[kSecAttrAccount as String] as? String,
                  let api = KeyedAPI.all.first(where: { $0.id == id }) else { continue }
            saved.insert(id)
            if item[kSecAttrGeneric as String] as? Data == Data([1]) {
                grants[id] = Grant(revision: UUID(), tool: api.tool)
            }
        }
    }

    func stop() {
        grants = [:]
        for transport in transports.values { transport.cancelAll() }
        transports = [:]
    }

    func save(_ api: KeyedAPI, key: String, enabled: Bool) throws {
        let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = saved.contains(api.id)
        var values = [kSecAttrGeneric as String: Data([enabled ? 1 : 0])]
        if !existing || !secret.isEmpty {
            guard !secret.isEmpty, secret.utf8.count <= 8192, secret.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw AgentFailure(message: "Enter a key or token without spaces or line breaks.")
            }
            values[kSecValueData as String] = Data(secret.utf8)
        }
        let status = existing
            ? SecItemUpdate(item(api) as CFDictionary, values as CFDictionary)
            : SecItemAdd(item(api).merging(values) { _, new in new } as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw AgentFailure(message: "Could not save the key. Check Fritz’s Keychain permissions.")
        }
        saved.insert(api.id)
        transports.removeValue(forKey: api.id)?.cancelAll()
        grants[api.id] = enabled ? Grant(revision: UUID(), tool: api.tool) : nil
    }

    func remove(_ api: KeyedAPI) throws {
        let status = SecItemDelete(item(api) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AgentFailure(message: "Could not remove the key from Keychain.")
        }
        saved.remove(api.id)
        transports.removeValue(forKey: api.id)?.cancelAll()
        grants.removeValue(forKey: api.id)
    }

    private func secret(_ api: KeyedAPI) throws -> String {
        var read = item(api)
        read[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(read as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            throw AgentFailure(message: "Could not read the key. Check Keychain permissions and the key in Remote Models.")
        }
        return key
    }

    func execute(_ tool: DesktopIntegrations.Tool, args: [String: String], scope: [String: Grant],
                 directory: URL, approve: @MainActor (IntegrationApproval) async -> Bool) async throws -> [String: Any] {
        guard let id = args["service"], let grant = scope[id], grant.tool == tool,
              let api = KeyedAPI.all.first(where: { $0.id == id && $0.tool == tool }) else {
            throw AgentFailure(message: "Choose an enabled service for this operation.")
        }
        func requireAccess() throws {
            try Task.checkCancellation()
            guard grants[id]?.revision == grant.revision else {
                throw AgentFailure(message: "API access changed. Start a new turn.")
            }
        }
        try requireAccess()
        let detection = tool == .apiDetectLanguage
        let translation = tool == .apiTranslate
        let limit = detection ? 200 : 1500
        guard let text = args["text"], text.unicodeScalars.count <= limit,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              args.count == (translation ? 3 : 2) else {
            throw AgentFailure(message: "Supply text of up to \(limit) characters.")
        }
        let target = args["target"] ?? ""
        if translation, target.wholeMatch(of: /[A-Za-z]{2,3}(-[A-Za-z]{2,4})?/) == nil {
            throw AgentFailure(message: "Supply the target language code, such as DE or EN-US.")
        }
        let title = detection ? "Identify Language?" : translation ? "Translate to \(target)?" : "Generate Speech?"
        let action = detection ? "Identify Language" : translation ? "Translate" : "Generate MP3"
        let notice = tool == .apiSpeech ? "Uses credits · Saves to Downloads" : "May use credits · Results shared with chat model"
        guard await approve(.init(title: title, destination: "\(api.name) · \(notice)", content: text, action: action)) else {
            return ["error": "The request was declined. Do not retry."]
        }
        try requireAccess()
        let transport = transports[id] ?? SpeechLanguageClient(agent: agent)
        transports[id] = transport
        let reply = try await transport.run(api.request(text: text, target: target), key: secret(api))
        try requireAccess()
        switch (api.output, reply) {
        case (.detection, .languages(let rows)): return ["source": api.name, "results": rows]
        case (.translation, .translation(let result)): return ["source": api.name, "translation": result]
        case (.speech, .audio(let data)):
            let file = try SpeechLanguageClient.saveAudio(data, kind: "Speech", directory: directory)
            return ["saved": true, "folder": "Downloads", "filename": file.lastPathComponent]
        default: throw AgentFailure(message: "Unexpected integration response from the Fritz agent.")
        }
    }
}
