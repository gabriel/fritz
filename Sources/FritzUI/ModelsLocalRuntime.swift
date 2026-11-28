import AppKit
import Darwin
import Fritz
import Foundation
import Observation
import Security

/// Owns one loopback API and its resident models. Chat harnesses remain thread-owned.
@MainActor @Observable public final class ModelsLocalRuntime: ModelsRuntimeStore {
    public typealias StartPolicy = ModelsStartPolicy
    public typealias Session = ModelsRuntimeSession

    public private(set) var installedIDs: Set<String> = []
    public private(set) var importedModels: [NativeModelDescriptor] = []
    public private(set) var sessions: [String: Session] = [:]
    public private(set) var service = Session()
    public private(set) var remoteService = Session()
    public private(set) var isLoading = false
    public var error: String?
    public private(set) var policyError: String?
    private var policies: [String: StartPolicy] = [:]
    @ObservationIgnored private let database: any ModelsPreferences
    @ObservationIgnored private var didApplyStartup = false
    @ObservationIgnored private var isShuttingDown = false
    @ObservationIgnored private var warningAlert: NSAlert?
    @ObservationIgnored private var warningModelID: String?
    @ObservationIgnored private var pendingStarts: [String] = []
    @ObservationIgnored private let agent: AgentClient
    private let executableURL: URL?
    private let environment: [String: String]
    private let arguments: [String]
    @ObservationIgnored private var remoteKey: String?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: Pipe?
    @ObservationIgnored private var output: Pipe?
    @ObservationIgnored private var stderr: Pipe?
    @ObservationIgnored private var pendingData = Data()
    @ObservationIgnored private var generation: UUID?

    public convenience init(agent: AgentClient, preferences: any ModelsPreferences) {
        var environment = ProcessInfo.processInfo.environment
        if environment["FRITZ_DATA_DIR"] == nil,
           let directory = Bundle.main.object(forInfoDictionaryKey: "FritzDataDirectory") as? String {
            environment["FRITZ_DATA_DIR"] = NSString(string: directory).expandingTildeInPath
        }
        if environment["FRITZ_MODELS_DIR"] == nil, let directory = Bundle.main.object(forInfoDictionaryKey: "FritzModelsDirectory") as? String {
            environment["FRITZ_MODELS_DIR"] = NSString(string: directory).expandingTildeInPath
        }
        self.init(agent: agent, preferences: preferences,
            executableURL: Bundle.main.resourceURL?.appendingPathComponent("fritz"), environment: environment)
    }
    public init(agent: AgentClient, preferences: any ModelsPreferences, executableURL: URL?, environment: [String: String], arguments: [String] = ["local-models", "serve", "--port", "0", "--managed"]) {
        self.agent = agent
        self.executableURL = executableURL
        self.environment = environment
        self.arguments = arguments
        self.database = preferences
        do {
            let stored: [String: String] = try preferences.setting("localModelStartPolicies") ?? [:]
            policies = stored.compactMapValues { $0 == StartPolicy.appStart.rawValue ? .appStart : nil }
        } catch { policyError = "Could not restore model startup settings: \(error.localizedDescription)" }
    }

    public func policy(for modelID: String) -> StartPolicy { policies[modelID] ?? .manual }

    public func setPolicy(_ policy: StartPolicy, for modelID: String) throws {
        if let policyError { throw AgentFailure(message: policyError) }
        var next = policies
        next[modelID] = policy == .appStart ? .appStart : nil
        try database.set(next, for: "localModelStartPolicies")
        policies = next
    }

    public func startAtAppLaunch(_ connections: [ProviderConnection]) async {
        startService()
        guard !didApplyStartup, !isShuttingDown, policyError == nil else { return }
        await refresh()
        guard !Task.isCancelled, !isShuttingDown, !didApplyStartup, error == nil else { return }
        didApplyStartup = true
        let configured = connections.filter { $0.provider == .fritz }.map(\.modelID)
        let modelIDs = configured + installedIDs.subtracting(configured).sorted()
        for modelID in modelIDs where policy(for: modelID) == .appStart {
            start(modelID)
        }
    }

    public func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let inventory: LocalModelInventory = try await agent.request("localModels.list")
            try Task.checkCancellation()
            installedIDs = inventory.installedIDs
            importedModels = inventory.importedModels ?? []
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }

    public func start(_ modelID: String) {
        guard !isShuttingDown else { return }
        guard installedIDs.contains(modelID) else {
            sessions[modelID] = Session(status: .failed, error: "Model is not installed.")
            return
        }
        if sessions[modelID]?.status == .stopping { return }
        guard sessions[modelID]?.status != .running, sessions[modelID]?.status != .starting,
              warningModelID != modelID, !pendingStarts.contains(modelID) else { return }
        pendingStarts.append(modelID)
        startNext()
    }

    private func startNext() {
        guard !isShuttingDown, warningAlert == nil, !pendingStarts.isEmpty else { return }
        let modelID = pendingStarts.removeFirst()
        let catalog = NativeModelDescriptor.catalog + importedModels
        if let model = catalog.first(where: { $0.id == modelID }),
           let warning = Self.memoryWarning(model: model, activeModels: catalog.filter {
               sessions[$0.id]?.status == .running || sessions[$0.id]?.status == .starting || sessions[$0.id]?.status == .stopping
           }, memoryGB: LocalModelHardware.current.memoryGB, availableGB: Self.availableMemoryGB) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Limited memory"
            alert.informativeText = warning
            alert.addButton(withTitle: "Start Anyway")
            alert.addButton(withTitle: "Cancel")
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow else {
                sessions[modelID] = Session(status: .failed, error: warning)
                    startNext()
                return
            }
            warningAlert = alert
            warningModelID = modelID
            alert.beginSheetModal(for: window) { [weak self] response in
                guard let self else { return }
                warningAlert = nil
                warningModelID = nil
                if response == .alertFirstButtonReturn, !isShuttingDown { load(modelID) }
                startNext()
            }
        } else {
            load(modelID)
            startNext()
        }
    }

    private func load(_ modelID: String) {
        guard !isShuttingDown else { return }
        startService()
        if command("start", modelID) {
            sessions[modelID] = Session(status: .starting, processID: service.processID)
        } else {
            sessions[modelID] = Session(status: .failed, error: service.error ?? "Local API is unavailable.")
        }
    }

    public static func memoryWarning(model: NativeModelDescriptor, activeModels: [NativeModelDescriptor],
                              memoryGB: Int, availableGB: Int?) -> String? {
        guard !activeModels.isEmpty else { return nil }
        let estimate = activeModels.reduce(model.memoryGB) { $0 + $1.memoryGB }
        guard estimate > memoryGB || (availableGB.map { model.memoryGB > $0 } ?? true) else { return nil }
        let available = availableGB.map { "About \($0) GB is available." } ?? "Available RAM could not be measured."
        return "Running these models is estimated to need \(estimate) GB RAM. This Mac has \(memoryGB) GB. \(available)"
    }

    private static var availableMemoryGB: Int? {
        guard let (stats, pageSize) = memoryStatistics() else { return nil }
        let pages = UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.speculative_count)
        return max(0, Int(pages * pageSize / 1_073_741_824) - 2)
    }

    /// System-wide physical memory in use, including wired and compressed pages.
    public static var usedMemoryBytes: UInt64? {
        guard let (stats, pageSize) = memoryStatistics() else { return nil }
        let occupied = Int64(stats.internal_page_count) + Int64(stats.wire_count)
            + Int64(stats.compressor_page_count) - Int64(stats.purgeable_count)
        return min(UInt64(max(0, occupied)) * pageSize, ProcessInfo.processInfo.physicalMemory)
    }

    private static func memoryStatistics() -> (vm_statistics64, UInt64)? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        var pageSize: vm_size_t = 0
        guard result == KERN_SUCCESS, host_page_size(host, &pageSize) == KERN_SUCCESS else { return nil }
        return (stats, UInt64(pageSize))
    }

    public func startService() {
        guard !isShuttingDown, process == nil else { return }
        guard let executable = executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path) else {
            service = Session(status: .failed, error: "The bundled fritz executable is missing.")
            return
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        let input = Pipe(), output = Pipe(), stderr = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = stderr
        let generation = UUID()
        self.generation = generation
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let bytes = handle.availableData
            guard !bytes.isEmpty else { return }
            Task { @MainActor [weak self] in self?.receive(bytes, generation: generation) }
        }
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let bytes = handle.availableData
            guard !bytes.isEmpty else { return }
            let message = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor [weak self] in
                guard let self, self.generation == generation, service.status == .starting else { return }
                service.error = message
            }
        }
        process.terminationHandler = { [weak self] process in
            Task { @MainActor [weak self] in self?.terminated(generation: generation, status: process.terminationStatus) }
        }
        do {
            try process.run()
            self.process = process
            self.input = input
            self.output = output
            self.stderr = stderr
            service = Session(status: .starting, processID: process.processIdentifier)
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            self.generation = nil
            service = Session(status: .failed, error: error.localizedDescription)
        }
    }

    @discardableResult private func command(_ action: String, _ modelID: String) -> Bool {
        sendControl(["action": action, "modelId": modelID])
    }

    private func sendControl(_ fields: [String: String]) -> Bool {
        guard let input, process?.isRunning == true else { return false }
        do {
            var data = try JSONSerialization.data(withJSONObject: fields)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
            return true
        } catch {
            service.error = "Could not control the local API: \(error.localizedDescription)"
            return false
        }
    }

    public func enableRemoteModels() {
        guard !isShuttingDown, remoteService.status == .stopped || remoteService.status == .failed else { return }
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
        }
        guard status == errSecSuccess else {
            remoteService = Session(status: .failed, error: "Could not create an access key.")
            return
        }
        let key = bytes.map { String(format: "%02x", $0) }.joined()
        startService()
        guard sendControl(["action": "enableRemote", "token": key]) else {
            remoteService = Session(status: .failed, error: service.error ?? "The local API is unavailable.")
            return
        }
        remoteKey = key
        remoteService = Session(status: .starting)
    }

    public func disableRemoteModels() {
        guard remoteService.status == .running else { return }
        guard sendControl(["action": "disableRemote"]) else {
            // Closing the private pipe also closes the remote listener.
            failService(service.error ?? "Could not stop the remote listener.")
            return
        }
        remoteKey = nil
        remoteService = Session(status: .stopping)
    }

    public func copyRemoteModelKey() {
        guard remoteService.status == .running, let remoteKey else { return }
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        clipboard.setString(remoteKey, forType: .string)
    }

    public func stop(_ modelID: String) {
        pendingStarts.removeAll { $0 == modelID }
        if warningModelID == modelID, let window = warningAlert?.window, let parent = window.sheetParent {
            parent.endSheet(window, returnCode: .alertSecondButtonReturn)
        }
        if command("stop", modelID) {
            sessions[modelID] = Session(status: .stopping, processID: service.processID,
                                        kvCacheBytes: sessions[modelID]?.kvCacheBytes)
        } else { sessions[modelID] = Session() }
    }

    public func stopAll() {
        isShuttingDown = true
        if let window = warningAlert?.window, let parent = window.sheetParent {
            parent.endSheet(window, returnCode: .alertSecondButtonReturn)
        }
        pendingStarts = []
        disposeService()
        sessions = [:]
        service = Session()
    }

    private func disposeService() {
        remoteKey = nil
        remoteService = Session()
        generation = nil
        output?.fileHandleForReading.readabilityHandler = nil
        stderr?.fileHandleForReading.readabilityHandler = nil
        try? input?.fileHandleForWriting.close()
        input = nil; output = nil; stderr = nil; pendingData = Data()
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    private func receive(_ bytes: Data, generation: UUID) {
        guard self.generation == generation else { return }
        pendingData.append(bytes)
        while let newline = pendingData.firstIndex(of: 10) {
            let line = pendingData[..<newline]
            let event = try? JSONDecoder().decode(ServiceEvent.self, from: Data(line))
            pendingData.removeSubrange(...newline)
            guard let event else { continue }
            switch event.type {
            case "service":
                service = Session(status: .running, processID: process?.processIdentifier, address: event.address)
            case "remoteModels":
                switch event.status {
                case "running":
                    remoteService = Session(status: .running, address: event.address)
                case "stopped":
                    remoteKey = nil
                    remoteService = Session()
                default:
                    remoteKey = nil
                    remoteService = Session(status: .failed, error: event.error)
                }
            case "model":
                guard let id = event.modelId, let status = event.status else { continue }
                let state: Session.Status
                switch status {
                case "starting": state = .starting
                case "running": state = .running
                case "stopped": state = .stopped
                default: state = .failed
                }
                if sessions[id]?.status == .stopping, state != .stopped { continue }
                sessions[id] = Session(status: state, processID: state == .stopped ? nil : service.processID,
                                       error: event.error, loadProgress: event.progress,
                                       kvCacheBytes: event.kvCacheBytes)
            default: break
            }
        }
    }

    private func terminated(generation: UUID, status: Int32) {
        guard self.generation == generation else { return }
        failService(service.error ?? "Local API exited with status \(status).")
    }

    private func failService(_ failure: String) {
        let wasSharing = remoteService.status != .stopped
        disposeService()
        if wasSharing { remoteService = Session(status: .failed, error: failure) }
        service = Session(status: .failed, error: failure)
        pendingStarts = []
        if let window = warningAlert?.window, let parent = window.sheetParent {
            parent.endSheet(window, returnCode: .alertSecondButtonReturn)
        }
        for id in sessions.keys { sessions[id] = Session(status: .failed, error: failure) }
    }
}

private struct ServiceEvent: Decodable {
    let type: String
    var modelId: String?
    var status: String?
    var address: String?
    var progress: Double?
    var kvCacheBytes: UInt64?
    public var error: String?
}

struct LocalModelInventory: Decodable {
    struct Model: Decodable { let id: String; let installed: Bool }
    let models: [Model]
    let importedModels: [NativeModelDescriptor]?
    var installedIDs: Set<String> { Set(models.filter(\.installed).map(\.id)) }
}
