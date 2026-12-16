import Foundation
import Metal

public struct LocalModelHardware: Sendable {
    public let memoryGB: Int
    public let appleSilicon: Bool
    public let metalAvailable: Bool

    public init(memoryGB: Int, appleSilicon: Bool, metalAvailable: Bool = true) {
        self.memoryGB = memoryGB
        self.appleSilicon = appleSilicon
        self.metalAvailable = metalAvailable
    }

    public static var current: Self {
        #if arch(arm64)
        let appleSilicon = true
        #else
        let appleSilicon = false
        #endif
        return Self(
            memoryGB: Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824),
            appleSilicon: appleSilicon,
            metalAvailable: MTLCreateSystemDefaultDevice() != nil
        )
    }

    public var summary: String {
        "\(appleSilicon ? "Apple silicon" : "Intel Mac") · \(memoryGB) GB memory"
    }

    public func canRun(_ model: NativeModelDescriptor) -> Bool {
        memoryGB >= model.memoryGB && (metalAvailable || !model.requiresMetal)
    }
}

public struct OllamaModelListing: Decodable, Identifiable, Sendable {
    public struct Variant: Decodable, Sendable {
        public let tag: String
        public let downloadSizes: [String]
        public let contextWindow: String?
        public let inputs: [String]?

        private enum CodingKeys: String, CodingKey {
            case tag, inputs
            case downloadSizes = "download_sizes"
            case contextWindow = "context_window"
        }
    }

    public enum Kind: String, CaseIterable, Sendable {
        case llm = "LLM"
        case decision = "Decision"
        case embedding = "Embedding"
        case speech = "Speech"
        case ocr = "OCR"

        public var category: AIModelCategory? {
            switch self {
            case .llm: .llm
            case .decision: .decision
            case .embedding, .speech, .ocr: nil
            }
        }
    }

    public let id: String
    public let name: String
    public let family: String
    public let description: String?
    public let capabilities: [String]
    public let referenceVariant: Variant?
    public let releaseDate: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, family, description, capabilities
        case referenceVariant = "reference_variant"
        case releaseDate = "release_date"
    }

    public var kind: Kind {
        if capabilities.contains("decision") { return .decision }
        if capabilities.contains("embedding") { return .embedding }
        if id == "phonon" { return .speech }
        if id == "glm-ocr" || id == "deepseek-ocr" { return .ocr }
        return .llm
    }

    public var url: URL {
        URL(string: "https://ollama.com/library")!.appending(path: id)
    }

    public var catalogCapabilities: [String] {
        capabilities.map { $0 == "thinking" ? "Reasoning" : $0.capitalized }
    }

    public var capabilitySummary: String {
        capabilities.map { $0.capitalized }.joined(separator: ", ")
    }
}

public struct NativeModelDescriptor: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let family: String
    public let category: AIModelCategory
    public let size: UInt64
    public let memoryGB: Int
    public let licenseURL: URL
    public let benchmarkScore: BenchmarkScore?
    public let kvCacheEstimate: KVCacheEstimate?
    public let runtimeVerified: Bool?
    private let capabilities: [String]?
    public let capabilityTests: [String: Bool]?

    public var catalogCapabilities: [String] {
        var tags = capabilities ?? []
        let tests = capabilityTests ?? [:]
        if ["tool_selection", "tool_arguments", "tool_result"].allSatisfy({ tests[$0] == true }) {
            tags.append("Verified tools")
        }
        if tests["structured_output"] == true { tags.append("Structured output") }
        if tests["reasoning_control"] == true { tags.append("Verified reasoning control") }
        for tag in ollamaListing?.catalogCapabilities ?? [] where tag != "Tools" && !tags.contains(tag) {
            tags.append(tag)
        }
        if tags.contains("Native tools") || tags.contains("Emulated tools") { tags.append("Tools") }
        if let runtimeVerified { tags.append(runtimeVerified ? "Verified chat" : "Unverified chat") }
        return tags
    }
    private let status: String?
    private let abliterated: Bool?
    private let engine: String?
    private let limit: CatalogLimit?
    private let quantizedKVCacheRecommendedThroughGB: Int?
    private let repository: String?
    private let files: [DownloadFile]?
    private let ollamaTag: String?
    private let ollamaLibraryID: String?
    private let catalogReleaseDate: String?
    private let diskBackedWeightBytes: UInt64?

    public var releaseDate: String? { catalogReleaseDate ?? ollamaListing?.releaseDate }
    public var residentWeightBytes: UInt64 { size - min(size, diskBackedWeightBytes ?? 0) }

    public var isFromOllama: Bool { ollamaTag != nil }

    private struct DownloadFile: Decodable, Equatable, Sendable {
        let url: URL
    }

    public var downloadSource: String? {
        if isFromOllama { return "Ollama" }
        if repository != nil || id.hasPrefix("hf-") { return "Hugging Face" }
        // Decision models can download files from more than one host.
        guard let files else { return nil }
        let hosts = Set(files.compactMap { $0.url.host })
        guard !hosts.isEmpty else { return nil }
        return hosts.sorted().map { $0 == "huggingface.co" ? "Hugging Face" : $0 }.joined(separator: ", ")
    }

    private var linkedOllamaID: String? {
        if let ollamaLibraryID { return ollamaLibraryID }
        guard isFromOllama, let id = repository?.split(separator: "/").last else { return nil }
        return String(id)
    }

    public var ollamaListing: OllamaModelListing? {
        linkedOllamaID.flatMap { Self.ollamaListingsByID[$0] }
    }

    public func recommendsQuantizedKVCache(on hardware: LocalModelHardware) -> Bool {
        guard let threshold = quantizedKVCacheRecommendedThroughGB else { return false }
        return hardware.canRun(self) && hardware.memoryGB <= threshold
    }

    private struct CatalogLimit: Decodable, Equatable, Sendable {
        let context: UInt32?
        let input: UInt32?
    }

    public var context: ModelContext? {
        limit.map {
            ModelContext(windowTokens: $0.context, inputTokens: $0.input, source: .fritz)
        }
    }

    public struct KVCacheEstimate: Decodable, Equatable, Sendable {
        public let tokens: UInt32
        public let standardBytes: UInt64
        public let quantizedBytes: UInt64?

        private enum CodingKeys: String, CodingKey {
            case tokens
            case standardBytes = "standard_bytes"
            case quantizedBytes = "quantized_bytes"
        }
    }

    public struct BenchmarkScore: Decodable, Equatable, Sendable {
        public let points: Int
        public let configuration: String
        public let sourceURL: URL

        private enum CodingKeys: String, CodingKey {
            case points, configuration
            case sourceURL = "source_url"
        }
    }

    fileprivate var requiresMetal: Bool { category == .llm || engine == "bosun" || engine == "pplx" }

    public init(id: String, name: String, size: UInt64, memoryGB: Int, licenseURL: URL,
                family: String = "Other", category: AIModelCategory = .llm, isAbliterated: Bool = false) {
        self.id = id
        self.name = name
        self.family = family
        self.category = category
        self.size = size
        self.memoryGB = memoryGB
        self.licenseURL = licenseURL
        status = nil
        abliterated = isAbliterated ? true : nil
        benchmarkScore = nil
        kvCacheEstimate = nil
        runtimeVerified = nil
        capabilities = nil
        capabilityTests = nil
        engine = nil
        limit = nil
        quantizedKVCacheRecommendedThroughGB = nil
        repository = nil
        files = nil
        ollamaTag = nil
        ollamaLibraryID = nil
        catalogReleaseDate = nil
        diskBackedWeightBytes = nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, family, category, size, status, abliterated, engine, limit, repository, files
        case diskBackedWeightBytes = "disk_backed_weight_bytes"
        case ollamaTag = "ollama_tag"
        case ollamaLibraryID = "ollama_library_id"
        case catalogReleaseDate = "release_date"
        case benchmarkScore = "benchmark_score"
        case kvCacheEstimate = "kv_cache_estimate"
        case runtimeVerified = "runtime_verified"
        case capabilities
        case capabilityTests = "capability_tests"
        case quantizedKVCacheRecommendedThroughGB = "quantized_kv_cache_recommended_through_gb"
        case memoryGB = "memory_gb", licenseURL = "license_url"
    }

    public var isAbliterated: Bool { abliterated == true }
    public var model: DiscoveredAIModel { .init(id: id, displayName: name, context: context) }
    public var downloadSummary: String {
        String(format: "%.2f GB download · %d GB RAM recommended", Double(size) / 1_000_000_000, memoryGB)
    }

    private struct Catalog: Decodable {
        struct Inventory: Decodable { let models: [NativeModelDescriptor] }
        struct OllamaInventory: Decodable { let models: [OllamaModelListing] }
        let local_chat: Inventory
        let local_decision: Inventory
        let ollama_local: OllamaInventory
    }

    private static let inventories: Catalog = {
        guard let catalog = try? BundledModelCatalog.decode(Catalog.self),
              !catalog.local_chat.models.isEmpty, !catalog.local_decision.models.isEmpty else {
            preconditionFailure("Missing or invalid bundled local model catalog")
        }
        return catalog
    }()

    public static let catalog = inventories.local_chat.models.filter { $0.status != "unavailable" }
    public static let decisionCatalog = inventories.local_decision.models
    public static let ollamaCatalog = inventories.ollama_local.models
    public static let standaloneOllamaListings: [OllamaModelListing] = {
        let nativeIDs = Set((catalog + decisionCatalog).compactMap(\.linkedOllamaID))
        return ollamaCatalog.filter { !nativeIDs.contains($0.id) }
    }()
    public static let ollamaCapabilities = Set(ollamaCatalog.flatMap(\.capabilities)).sorted()
    private static let ollamaListingsByID = Dictionary(uniqueKeysWithValues: ollamaCatalog.map { ($0.id, $0) })
}

