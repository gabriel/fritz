import AppKit
import Darwin
import Fritz
import Foundation
import Observation
import Security

/// Coordinates ownership of the app's one resident local language model.
@MainActor public final class LocalModelSlot {
    private var latest: UUID?
    private var active: (id: UUID, stop: () -> Task<Void, Never>?)?

    public init() {}

    public func request(_ id: UUID) { latest = id }

    public func acquire(_ id: UUID, stop: @escaping () -> Task<Void, Never>?) async throws {
        try Task.checkCancellation()
        guard latest == id else { throw CancellationError() }
        if let retirement = active?.stop() { await retirement.value }
        try Task.checkCancellation()
        guard latest == id else { throw CancellationError() }
        active = (id, stop)
    }

    public func release(_ id: UUID) {
        if active?.id == id { active = nil }
        if latest == id { latest = nil }
    }

    public func stop() {
        latest = nil
        _ = active?.stop()
    }
}

/// Owns the loopback API and its explicitly started models.
@MainActor @Observable public final class ModelsLocalRuntime: ModelsRuntimeStore {
    public typealias Session = ModelsRuntimeSession

    /// The desktop app can publish its existing chat worker through the Local API.
    @MainActor public struct SharedChat {
        public typealias WaitForWorker = @MainActor (@escaping (Double) -> Void) async throws -> String

        let confirm: (String, @escaping () -> Void) -> Void
        let start: (String) -> WaitForWorker
        let stop: (String) -> Void

        public init(confirm: @escaping (String, @escaping () -> Void) -> Void,
                    start: @escaping (String) -> WaitForWorker,
                    stop: @escaping (String) -> Void) {
            self.confirm = confirm
            self.start = start
            self.stop = stop
        }
    }

    public private(set) var installedIDs: Set<String> = []
    private(set) var hasCheckedInventory = false
    public private(set) var importedModels: [NativeModelDescriptor] = []
    public private(set) var sessions: [String: Session] = [:]
    public private(set) var service = Session()
    public private(set) var remoteService = Session()
    public private(set) var isLoading = false
    public var error: String?
    @ObservationIgnored private var isShuttingDown = false
    @ObservationIgnored private var decisionRequest: (model: String, id: String)?
    @ObservationIgnored private var modelTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var modelCompletions: [String: CheckedContinuation<Void, Never>] = [:]
    private let modelSlot: LocalModelSlot
    private let sharedChat: SharedChat?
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

    public convenience init(agent: AgentClient, modelSlot: LocalModelSlot = LocalModelSlot(),
                            sharedChat: SharedChat? = nil) {
        var environment = ProcessInfo.processInfo.environment
        if environment["FRITZ_DATA_DIR"] == nil,
           let directory = Bundle.main.object(forInfoDictionaryKey: "FritzDataDirectory") as? String {
            environment["FRITZ_DATA_DIR"] = NSString(string: directory).expandingTildeInPath
        }
        if environment["FRITZ_MODELS_DIR"] == nil, let directory = Bundle.main.object(forInfoDictionaryKey: "FritzModelsDirectory") as? String {
            environment["FRITZ_MODELS_DIR"] = NSString(string: directory).expandingTildeInPath
        }
        self.init(agent: agent,
            executableURL: Bundle.main.resourceURL?.appendingPathComponent("fritz"),
            environment: environment, modelSlot: modelSlot, sharedChat: sharedChat)
    }
    public init(agent: AgentClient, executableURL: URL?, environment: [String: String], arguments: [String] = ["local-models", "serve", "--port", "0", "--managed"],
                modelSlot: LocalModelSlot = LocalModelSlot(), sharedChat: SharedChat? = nil) {
        self.agent = agent
        self.executableURL = executableURL
        self.environment = environment
        self.arguments = arguments
        self.modelSlot = modelSlot
        self.sharedChat = sharedChat
    }

    public func refresh() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let inventory = try await LocalModelInventory.load("localModels.list", from: agent)
            try Task.checkCancellation()
            installedIDs = inventory.installedIDs
            importedModels = inventory.importedModels ?? []
            hasCheckedInventory = true
            error = nil
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    public func start(_ modelID: String) {
        guard !isShuttingDown else { return }
        if NativeModelDescriptor.decisionCatalog.contains(where: { $0.id == modelID }) {
            startDecision(modelID)
            return
        }
        guard installedIDs.contains(modelID) else {
            sessions[modelID] = Session(status: .failed, error: "Model is not installed.")
            return
        }
        guard modelTasks[modelID] == nil else { return }
        if let sharedChat {
            sharedChat.confirm(modelID) { [weak self] in
                self?.startLanguageModel(modelID)
            }
        } else {
            startLanguageModel(modelID)
        }
    }

    private func startLanguageModel(_ modelID: String) {
        guard !isShuttingDown, modelTasks[modelID] == nil, installedIDs.contains(modelID) else { return }
        let id = UUID()
        if sharedChat == nil { modelSlot.request(id) }
        sessions[modelID] = Session(status: .starting)
        let waitForWorker = sharedChat?.start(modelID)
        modelTasks[modelID] = Task { [self] in
            defer {
                if sharedChat == nil { modelSlot.release(id) }
                modelTasks[modelID] = nil
            }
            do {
                let control: [String: String]
                if let waitForWorker {
                    let socket = try await waitForWorker { [weak self] progress in
                        guard self?.sessions[modelID]?.status == .starting else { return }
                        self?.sessions[modelID]?.loadProgress = progress
                    }
                    try Task.checkCancellation()
                    control = ["action": "attach", "modelId": modelID, "socket": socket]
                } else {
                    try await modelSlot.acquire(id) { [weak self] in
                        self?.stop(modelID)
                        return self?.modelTasks[modelID]
                    }
                    control = ["action": "start", "modelId": modelID]
                }
                startService()
                guard sendControl(control) else {
                    sessions[modelID] = Session(status: .failed, error: service.error ?? "Local API is unavailable.")
                    return
                }
                sessions[modelID]?.processID = service.processID
                await withCheckedContinuation { modelCompletions[modelID] = $0 }
            } catch is CancellationError {
                sessions[modelID] = Session()
            } catch {
                sessions[modelID] = Session(status: .failed, error: error.localizedDescription)
            }
        }
    }

    private func startDecision(_ modelID: String) {
        if let decisionRequest {
            if decisionRequest.model != modelID {
                sessions[modelID] = Session(status: .failed, error: "Stop the running local decision model before starting another.")
            }
            return
        }
        let id = UUID().uuidString
        decisionRequest = (modelID, id)
        sessions[modelID] = Session(status: .starting)
        let events = agent.stream(method: "decisions.startLocal", params: ["modelId": modelID], id: id)
        modelTasks[modelID] = Task { [self] in
            defer {
                decisionRequest = nil
                modelTasks[modelID] = nil
            }
            do {
                for try await data in events {
                    guard !isShuttingDown, sessions[modelID]?.status != .stopping else { continue }
                    let event = try JSONDecoder().decode(AgentEvent.self, from: data)
                    if event.type == "decision_ready" {
                        sessions[modelID] = Session(status: .running, processID: event.processId)
                    }
                }
                if !isShuttingDown { sessions[modelID] = Session() }
            } catch is CancellationError {
                if !isShuttingDown { sessions[modelID] = Session() }
            } catch {
                if !isShuttingDown { sessions[modelID] = Session(status: .failed, error: error.localizedDescription) }
            }
        }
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
            terminateService(service.error ?? "Could not stop the remote listener.")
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
        guard let task = modelTasks[modelID], sessions[modelID]?.status != .stopping else { return }
        sessions[modelID]?.status = .stopping
        if let decisionRequest, decisionRequest.model == modelID {
            agent.cancel(decisionRequest.id, waitForCompletion: true)
            return
        }
        sharedChat?.stop(modelID)
        stopAPIModel(modelID, task: task)
    }

    public func sharedChatStopped(_ modelID: String) {
        guard let task = modelTasks[modelID], modelCompletions[modelID] != nil,
              sessions[modelID]?.status != .stopping else { return }
        sessions[modelID]?.status = .stopping
        stopAPIModel(modelID, task: task)
    }

    private func stopAPIModel(_ modelID: String, task: Task<Void, Never>) {
        guard modelCompletions[modelID] != nil else {
            task.cancel()
            return
        }
        if !command("stop", modelID) {
            terminateService(service.error ?? "Could not stop the local model.")
        }
    }

    public func stopAll() {
        isShuttingDown = true
        if let decisionRequest { agent.cancel(decisionRequest.id, waitForCompletion: true) }
        for task in modelTasks.values { task.cancel() }
        disposeService()
        finishModels()
        sessions = [:]
        service = Session()
    }

    private func terminateService(_ failure: String) {
        service.error = failure
        // Keep the termination handler attached until the process has released its weights.
        try? input?.fileHandleForWriting.close()
        input = nil
        if let process {
            if process.isRunning { process.terminate() }
        } else {
            failService(failure)
        }
    }

    private func finishModels() {
        for completion in modelCompletions.values { completion.resume() }
        modelCompletions.removeAll()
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
                guard let id = event.modelId, let status = event.status, modelCompletions[id] != nil else { continue }
                let state: Session.Status
                switch status {
                case "starting": state = .starting
                case "running": state = .running
                case "stopped": state = .stopped
                default: state = .failed
                }
                if sessions[id]?.status == .stopping, state != .stopped { continue }
                sessions[id] = Session(status: state, processID: state == .stopped ? nil : service.processID,
                                       error: event.error, loadProgress: event.progress)
                if state == .stopped || state == .failed {
                    modelCompletions.removeValue(forKey: id)?.resume()
                }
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
        for id in modelCompletions.keys { sessions[id] = Session(status: .failed, error: failure) }
        finishModels()
    }
}

private struct ServiceEvent: Decodable {
    let type: String
    var modelId: String?
    var status: String?
    var address: String?
    var progress: Double?
    public var error: String?
}

struct LocalModelInventory: Decodable, Sendable {
    struct Model: Decodable, Sendable { let id: String; let installed: Bool }
    let models: [Model]
    let importedModels: [NativeModelDescriptor]?
    var installedIDs: Set<String> { Set(models.filter(\.installed).map(\.id)) }

    static func load(_ method: String, from agent: AgentClient) async throws -> Self {
        try await withThrowingTaskGroup(of: Self.self) { group in
            group.addTask { try await agent.request(method) }
            group.addTask {
                try await Task.sleep(for: .seconds(10))
                throw AgentFailure(message: "Checking local model files timed out. Check that the model storage folder is accessible, then try again.")
            }
            defer { group.cancelAll() }
            guard let inventory = try await group.next() else { throw CancellationError() }
            return inventory
        }
    }
}
