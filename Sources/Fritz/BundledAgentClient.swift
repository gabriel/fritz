import Foundation

extension AgentClient {
    public convenience init(bundle: Bundle = .main) {
        self.init(executableURL: bundle.resourceURL?.appendingPathComponent("fritz"),
                  environment: Self.bundledEnvironment(bundle))
    }

    package static func bundledEnvironment(_ bundle: Bundle) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["FRITZ_KEYCHAIN_SERVICE"] = bundle.object(forInfoDictionaryKey: "FritzKeychainService") as? String
        environment["FRITZ_SESSION_KEYCHAIN_SERVICE"] = bundle.object(forInfoDictionaryKey: "FritzSessionKeychainService") as? String
        environment["FRITZ_WORKSPACE_DIR"] = nil
        if environment["FRITZ_DATA_DIR"] == nil,
           let directory = bundle.object(forInfoDictionaryKey: "FritzDataDirectory") as? String {
            let configuration = bundle.object(forInfoDictionaryKey: "FritzConfigurationDirectory") as? String ?? directory
            environment["FRITZ_DATA_DIR"] = NSString(string: configuration).expandingTildeInPath
            environment["FRITZ_WORKSPACE_DIR"] = NSString(string: directory).expandingTildeInPath
        }
        if environment["FRITZ_MODELS_DIR"] == nil,
           let directory = bundle.object(forInfoDictionaryKey: "FritzModelsDirectory") as? String {
            environment["FRITZ_MODELS_DIR"] = NSString(string: directory).expandingTildeInPath
        }
        return environment
    }
}
