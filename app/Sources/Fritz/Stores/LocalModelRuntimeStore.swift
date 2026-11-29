import Fritz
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

    init(agent: AgentClient, slot: LocalModelSlot = LocalModelSlot()) {
        self.agent = agent
        self.slot = slot
    }

    func start(_ model: ChatModelOption, connectionID: UUID, harness: HarnessSettings, quantized: Bool) -> Run {
        if let current, current.status.id == model.modelID, current.status.phase != .stopping {
            return current
        }
        current?.stop()
        let run = Run(agent: agent, model: model)
        current = run
        slot.request(run.id)
        run.task = Task {
            defer {
                slot.release(run.id)
                if current === run { current = nil }
                run.finish()
            }
            do {
                try await slot.acquire(run.id) { [weak run = run] in
                    run?.stop()
                    return run?.task
                }
                run.hasStarted = true
                for try await data in agent.stream(method: "chat.startLocal", params: [
                    "connectionId": connectionID.uuidString, "model": model.modelID,
                    "context": harness.requestParameters, "quantizeKVCache": quantized,
                ], id: run.id.uuidString) {
                    guard run.status.phase != .stopping else { continue }
                    let event = try JSONDecoder().decode(AgentEvent.self, from: data)
                    if event.type == "model_loading" {
                        run.status.loadProgress = event.progress
                    } else if event.type == "activity", let tokens = event.contextTokens.flatMap(UInt32.init(exactly:)) {
                        if harness.contextTokens == 0, tokens > 0 {
                            automaticContextFits[quantized, default: [:]][model.modelID] = tokens
                        }
                        run.loaded(tokens: tokens, kvCacheBytes: event.kvCacheBytes, allocatedBytes: event.allocatedBytes)
                    }
                }
            } catch {
                run.finish(error)
            }
        }
        return run
    }

    func stop(_ modelID: String) {
        if current?.status.id == modelID { current?.stop() }
    }

    @MainActor @Observable final class Run {
        let id = UUID()
        fileprivate(set) var status: LocalModelStatus
        private(set) var contextTokens: UInt32?
        @ObservationIgnored fileprivate var task: Task<Void, Never>?
        @ObservationIgnored fileprivate var hasStarted = false
        @ObservationIgnored private var failure: (any Error)?
        @ObservationIgnored private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
        @ObservationIgnored private var turns: Set<UUID> = []
        private let agent: AgentClient

        fileprivate init(agent: AgentClient, model: ChatModelOption) {
            self.agent = agent
            status = LocalModelStatus(id: model.modelID, name: model.displayName, phase: .starting)
        }

        var isLoaded: Bool { status.phase == .loaded || status.phase == .running }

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

        func endTurn(_ turn: UUID) {
            turns.remove(turn)
            if turns.isEmpty, status.phase == .running { status.phase = .loaded }
        }

        fileprivate func loaded(tokens: UInt32, kvCacheBytes: UInt64?, allocatedBytes: UInt64?) {
            contextTokens = tokens
            status.phase = .loaded
            status.kvCacheBytes = kvCacheBytes
            status.allocatedBytes = allocatedBytes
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
