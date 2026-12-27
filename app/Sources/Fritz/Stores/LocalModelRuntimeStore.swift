import Fritz
import FritzModelsRuntime
import FritzUI
import Foundation
import Observation

typealias LocalModelRuntimeStore = ModelsLocalRuntime

/// The app's resident chat model. Threads borrow it for individual turns.
@MainActor @Observable final class LocalChatRuntime {
    private(set) var current: Run?
    private(set) var automaticContextFits: [Bool: [String: UInt32]] = [:]
    private let agent: AgentClient
    private let slot: LocalModelSlot
    private let shareLocalAPI: Bool
    @ObservationIgnored var sharedChatStopped: ((String) -> Void)?
    @ObservationIgnored var confirmSwitch: ((_ current: String, _ next: String, _ reply: @escaping (Bool) -> Void) -> Void)?
    @ObservationIgnored private var isConfirmingSwitch = false

    init(agent: AgentClient, slot: LocalModelSlot = LocalModelSlot(), shareLocalAPI: Bool = false) {
        self.agent = agent
        self.slot = slot
        self.shareLocalAPI = shareLocalAPI
    }

    func confirmStart(_ modelID: String, name: String, start: @escaping () -> Void) {
        guard let current, current.status.id != modelID, current.status.phase != .stopping,
              let confirmSwitch else {
            start()
            return
        }
        guard !isConfirmingSwitch else { return }
        isConfirmingSwitch = true
        let activeID = current.id
        confirmSwitch(current.status.name, name) { [weak self] allowed in
            guard let self else { return }
            self.isConfirmingSwitch = false
            guard allowed else { return }
            if self.current?.id == activeID { start() }
            else { self.confirmStart(modelID, name: name, start: start) }
        }
    }

    func start(_ model: ChatModelOption, connectionID: UUID?, harness: HarnessSettings, quantized: Bool) -> Run {
        if let current, current.status.id == model.modelID, current.status.phase != .stopping {
            return current
        }
        current?.stop()
        let run = Run(agent: agent, model: model, automatic: harness.contextTokens == 0)
        current = run
        slot.request(run.id)
        run.task = Task {
            defer {
                slot.release(run.id)
                if current === run { current = nil }
                run.finish()
                sharedChatStopped?(model.modelID)
            }
            do {
                try await slot.acquire(run.id) { [weak run = run] in
                    run?.stop()
                    return run?.task
                }
                run.hasStarted = true
                var params: [String: Any] = [
                    "model": model.modelID, "context": harness.requestParameters,
                    "quantizeKVCache": quantized, "shareLocalApi": shareLocalAPI,
                ]
                if let connectionID { params["connectionId"] = connectionID.uuidString }
                for try await data in agent.stream(method: "chat.startLocal", params: params, id: run.id.uuidString) {
                    guard run.status.phase != .stopping else { continue }
                    let event = try JSONDecoder().decode(AgentEvent.self, from: data)
                    if event.type == "model_loading" {
                        run.status.loadProgress = event.progress
                        if let progress = event.progress { run.reportAPIProgress?(progress) }
                    } else if event.type == "activity", let tokens = event.contextTokens.flatMap(UInt32.init(exactly:)) {
                        if let memory = event.modelMemory {
                            record(memory, for: run)
                        }
                        run.loaded(tokens: tokens, apiSocket: event.localApiSocket)
                    }
                }
            } catch {
                run.finish(error)
            }
        }
        return run
    }

    func record(_ memory: LocalModelMemory, for run: Run) {
        guard current === run, run.status.phase != .stopping, memory.contextTokens > 0 else { return }
        run.contextTokens = memory.contextTokens
        run.status.memory = memory
        if run.automatic {
            automaticContextFits[memory.quantized, default: [:]][run.status.id] = memory.contextTokens
        }
    }

    func stop(_ modelID: String) {
        if current?.status.id == modelID { current?.stop() }
    }

    @MainActor @Observable final class Run {
        let id = UUID()
        fileprivate(set) var status: LocalModelStatus
        fileprivate(set) var contextTokens: UInt32?
        fileprivate let automatic: Bool
        @ObservationIgnored fileprivate var task: Task<Void, Never>?
        @ObservationIgnored fileprivate var hasStarted = false
        @ObservationIgnored private var failure: (any Error)?
        @ObservationIgnored private var apiSocket: String?
        @ObservationIgnored fileprivate var reportAPIProgress: ((Double) -> Void)?
        @ObservationIgnored private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
        @ObservationIgnored private var turns: Set<UUID> = []
        private let agent: AgentClient

        fileprivate init(agent: AgentClient, model: ChatModelOption, automatic: Bool) {
            self.automatic = automatic
            self.agent = agent
            status = LocalModelStatus(id: model.modelID, name: model.displayName, phase: .starting)
        }

        var isLoaded: Bool { status.phase == .loaded || status.phase == .running }

        func localAPIEndpoint(reportProgress: @escaping (Double) -> Void) async throws -> String {
            if let loadProgress = status.loadProgress { reportProgress(loadProgress) }
            reportAPIProgress = reportProgress
            defer { reportAPIProgress = nil }
            let waiter = UUID()
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try await waitUntilLoaded(waiter)
            } onCancel: {
                Task { @MainActor in self.cancelWait(waiter) }
            }
            guard let apiSocket else { throw AgentFailure(message: "The local worker did not open its Local API connection.") }
            return apiSocket
        }

        func waitUntilLoaded(_ turn: UUID) async throws {
            if status.phase == .starting, failure == nil {
                try await withCheckedThrowingContinuation { waiters[turn] = $0 }
            }
            try requireLoaded()
        }

        func requireLoaded() throws {
            guard isLoaded else {
                throw failure ?? AgentFailure(message: "The local model stopped before the message could be sent.")
            }
        }

        func cancelWait(_ turn: UUID) {
            waiters.removeValue(forKey: turn)?.resume(throwing: CancellationError())
        }

        func beginTurn(_ turn: UUID) throws {
            try requireLoaded()
            turns.insert(turn)
            status.phase = .running
        }

        func recordUsage(_ call: ChatUsageCall, timing: [String: Any]? = nil) {
            guard call.reported, !call.localDecision, call.inputTokens > 0 else { return }
            status.lastUsage = LocalModelUsage(inputTokens: call.inputTokens, cachedInputTokens: call.cachedInputTokens,
                                               outputTokens: call.outputTokens)
            status.lastTiming = timing.flatMap { values in
                guard let elapsed = values["elapsed"] as? Double, elapsed > 0 else { return nil }
                return LocalModelTiming(elapsed: elapsed, firstText: values["firstText"] as? Double)
            }
        }

        func endTurn(_ turn: UUID) {
            turns.remove(turn)
            if turns.isEmpty, status.phase == .running { status.phase = .loaded }
        }

        fileprivate func loaded(tokens: UInt32, apiSocket: String?) {
            contextTokens = tokens
            self.apiSocket = apiSocket
            status.phase = .loaded
            for waiter in waiters.values { waiter.resume() }
            waiters.removeAll()
        }

        fileprivate func finish(_ error: any Error = AgentFailure(message: "The local model stopped.")) {
            status.phase = .stopping
            if failure == nil { failure = error }
            for waiter in waiters.values { waiter.resume(throwing: error) }
            waiters.removeAll()
        }

        fileprivate func stop() {
            guard status.phase != .stopping else { return }
            finish(CancellationError())
            if hasStarted { agent.cancel(id.uuidString, waitForCompletion: true) }
            else { task?.cancel() }
        }
    }
}
