import Foundation
import Metal
import ModelCatalogTypes
import ModelCatalogUpdates

public struct LocalModelHardware: Sendable {
    public let memoryGB: Int
    public let appleSilicon: Bool
    public let metalAvailable: Bool
    public let chip: String?

    public init(memoryGB: Int, appleSilicon: Bool, metalAvailable: Bool = true, chip: String? = nil) {
        self.memoryGB = memoryGB
        self.appleSilicon = appleSilicon
        self.metalAvailable = metalAvailable
        self.chip = chip
    }

    public static var current: Self {
        #if arch(arm64)
        let appleSilicon = true
        #else
        let appleSilicon = false
        #endif
        let device = MTLCreateSystemDefaultDevice()
        return Self(
            memoryGB: Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824),
            appleSilicon: appleSilicon,
            metalAvailable: device != nil, chip: device?.name
        )
    }

    public var summary: String {
        "\(appleSilicon ? "Apple silicon" : "Intel Mac") · \(memoryGB) GB memory"
    }

    public func canRun(memoryGB: Int, requiresMetal: Bool = true) -> Bool {
        self.memoryGB >= memoryGB && (metalAvailable || !requiresMetal)
    }
}

/// The loaded GGUF's buffer sizes, captured after context fitting by fritz-gguf.
public struct LocalModelMemory: Decodable, Equatable, Sendable {
    public let weightBytes: UInt64
    public let contextBytes: UInt64
    public let computeBytes: UInt64
    public let mappedBytes: UInt64
    public let contextTokens: UInt32
    public let quantized: Bool

    /// On-demand mappings are separate from the buffers allocated at load.
    public var bufferBytes: UInt64 { weightBytes + contextBytes + computeBytes }
}

/// Inference-only wall time, including prompt processing and reasoning.
public struct LocalModelTiming: Decodable, Equatable, Sendable {
    public let elapsed: Double
    public let firstText: Double?

    public init(elapsed: Double, firstText: Double?) {
        self.elapsed = elapsed
        self.firstText = firstText
    }
}

/// One completed local inference call. Cached input is a subset of the prompt.
public struct LocalModelUsage: Decodable, Equatable, Sendable {
    public let inputTokens: UInt64
    public let cachedInputTokens: UInt64
    public let outputTokens: UInt64

    public init(inputTokens: UInt64, cachedInputTokens: UInt64, outputTokens: UInt64) {
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
    }
}

// Preserve the public FritzChatCore names for hosts that only link the chat UI.
public typealias KVCacheEstimate = ModelCatalogTypes.KVCacheEstimate
public typealias LocalModelVerification = ModelCatalogTypes.LocalModelVerification
public typealias LocalModelEvaluation = ModelCatalogTypes.LocalModelEvaluation
public typealias NativeCatalogUpdates = ModelCatalogUpdates.CatalogUpdates
public typealias NativeCatalogRelease = ModelCatalogUpdates.CatalogRelease

public enum LocalModelCapabilities {
    public static func tags(_ capabilities: [String]?, tests capabilityTests: [String: Bool]?,
                            runtimeVerified: Bool?, additional: [String] = []) -> [String] {
        var tags = capabilities ?? []
        let tests = capabilityTests ?? [:]
        if ["tool_selection", "tool_arguments", "tool_result"].allSatisfy({ tests[$0] == true }) {
            tags.append("Verified tools")
        }
        if tests["structured_output"] == true { tags.append("Structured output") }
        if tests["reasoning_control"] == true { tags.append("Verified reasoning control") }
        for tag in additional where tag != "Tools" && !tags.contains(tag) {
            tags.append(tag)
        }
        if tags.contains("Native tools") || tags.contains("Emulated tools") { tags.append("Tools") }
        if let runtimeVerified { tags.append(runtimeVerified ? "Verified chat" : "Unverified chat") }
        return tags
    }
}

public struct ModelContext: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable { case provider, catalog, fritz, unknown }
    public let windowTokens: UInt32?
    public let inputTokens: UInt32?
    public let outputTokens: UInt32?
    public let effectiveWindowTokens: UInt32?
    public let source: Source

    public init(windowTokens: UInt32? = nil, inputTokens: UInt32? = nil, outputTokens: UInt32? = nil,
                effectiveWindowTokens: UInt32? = nil, source: Source) {
        self.windowTokens = windowTokens
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.effectiveWindowTokens = effectiveWindowTokens
        self.source = source
    }

    public static func compactTokenCount(_ tokens: UInt64) -> String {
        switch tokens {
        case 999_500...:
            return "\((Double(tokens) / 1_000_000).formatted(.number.precision(.fractionLength(0...1))))M"
        case 1_000...:
            return "\((Double(tokens) / 1_000).formatted(.number.precision(.fractionLength(0))))k"
        default:
            return tokens.formatted()
        }
    }

    public var summary: String {
        var details: [String] = []
        if let windowTokens { details.append("\(windowTokens.formatted()) context tokens") }
        if let effectiveWindowTokens, effectiveWindowTokens != windowTokens {
            let label = source == .fritz ? "tokens in Fritz" : "effective context tokens"
            details.append("\(effectiveWindowTokens.formatted()) \(label)")
        }
        if let inputTokens { details.append("\(inputTokens.formatted()) input tokens") }
        if let outputTokens { details.append("\(outputTokens.formatted()) output tokens") }
        return details.isEmpty ? "Context limit unknown" : details.joined(separator: " · ")
    }
}

public enum ChatReasoningEffort: String, CaseIterable, Codable, Identifiable, Sendable {
    case none, on, minimal, low, medium, high, xhigh, max
    public var id: String { rawValue }
    public var displayName: String { self == .none ? "Off" : self == .xhigh ? "Extra High" : rawValue.capitalized }
}

public struct ModelGuidance: Sendable {
    public struct Option: Decodable, Sendable {
        public let type: String
        public let tags: [String]?
        public let values: [ChatReasoningEffort]?
        public let `default`: ChatReasoningEffort?
        public var choices: [ChatReasoningEffort] { type == "toggle" ? [.none, .on] : values ?? [] }
    }

    public let description: String?
    public let efforts: [ChatReasoningEffort]
    public let defaultEffort: ChatReasoningEffort?
    private let reasons: Bool

    public var reasoningSummary: String? {
        guard let defaultEffort else { return reasons ? "Reasoning managed by the model" : nil }
        if efforts.count == 1 { return "Reasoning effort · \(defaultEffort.displayName) only" }
        let labels = efforts.map { $0.displayName + ($0 == defaultEffort ? " (default)" : "") }
        return "Reasoning effort · " + labels.joined(separator: ", ")
    }

    public var details: String {
        [description, reasoningSummary].compactMap { $0 }.joined(separator: "\n")
    }

    public init(description: String?, efforts: [ChatReasoningEffort] = [],
                defaultEffort: ChatReasoningEffort? = nil, reasons: Bool = false) {
        self.description = description
        self.efforts = efforts
        self.defaultEffort = defaultEffort
        self.reasons = reasons
    }
}

/// Only display metadata crosses the boundary from a host's model inventory.
/// There is no requirement to link a provider registry, service or agent.
public protocol LocalModelMetadata: Sendable {
    var name: String { get }
    var family: String { get }
    var size: UInt64 { get }
    var residentWeightBytes: UInt64 { get }
    var memoryGB: Int { get }
    var downloadSource: String? { get }
    var isAbliterated: Bool { get }
    var isArchived: Bool { get }
    var releaseDate: String? { get }
    var runtimeVerified: Bool? { get }
    var localEvaluation: LocalModelEvaluation? { get }
    var hardwareVerifications: [LocalModelVerification]? { get }
    var catalogCapabilities: [String] { get }
    var kvCacheEstimate: KVCacheEstimate? { get }
    var context: ModelContext? { get }
    var requiresMetal: Bool { get }
    func recommendsQuantizedKVCache(on hardware: LocalModelHardware) -> Bool
}

public extension LocalModelMetadata {
    var isArchived: Bool { false }
    var localEvaluation: LocalModelEvaluation? { nil }
    var hardwareVerifications: [LocalModelVerification]? { nil }

    /// An archive flag only changes discovery. Installed weights stay in the main list.
    func belongsInArchive(installed: Bool) -> Bool {
        isArchived && !installed
    }
}
