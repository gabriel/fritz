import Foundation
import Observation

public struct AgentFailure: LocalizedError {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct AgentEvent: Decodable, Sendable {
    public let processId: Int32?
    public let contextTokens: Int?
    public let localApiSocket: String?
    public let usedContextTokens: UInt64?
    public let estimated: Bool?
    public let progress: Double?
    public let id: String
    public let type: String
    public let text: String?
    public let message: String?
    public let toolCallId: String?
    public let name: String?
    public let summary: String?
    public let details: String?
    public let historyDetails: String?
    public let success: Bool?
}

/// One app-owned process. Private pipes carry requests and credentials; stdout is protocol only.
@MainActor @Observable public final class AgentClient {
    public private(set) var isRunning = false
    public private(set) var startupError: String?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var pending: [String: AsyncThrowingStream<Data, Error>.Continuation] = [:]
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()

    private let executableURL: URL?
    private let arguments: [String]
    private let environment: [String: String]

    /// The host owns executable selection and environment; never put credentials in either.
    public init(
        executableURL: URL?,
        arguments: [String] = ["--agent"],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.environment = environment
    }

    public func start() {
        guard process == nil else { return }
        let process = Process()
        guard let executableURL, FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            startupError = "The bundled agent is missing. Build the complete app before starting it."
            return
        }
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = environment
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            self.process = process
            self.input = stdin.fileHandleForWriting
            self.isRunning = true
            self.startupError = nil
            let token = UUID()
            generation = token
            let handle = stdout.fileHandleForReading
            reader = Task.detached { [weak self] in
                var buffer = Data()
                while !Task.isCancelled {
                    let data = handle.availableData
                    if data.isEmpty { break }
                    buffer.append(data)
                    while let newline = buffer.firstIndex(of: 10) {
                        let line = Data(buffer[..<newline])
                        buffer.removeSubrange(...newline)
                        await self?.receive(line, generation: token)
                    }
                }
                await self?.disconnected(generation: token)
            }
        } catch { startupError = error.localizedDescription }
    }

    public func stop() {
        generation = UUID()
        reader?.cancel()
        try? input?.close()
        if process?.isRunning == true { process?.terminate() }
        process = nil
        input = nil
        isRunning = false
        finishPending("The Fritz agent stopped.")
    }

    public func restart() { stop(); start() }

    public func stream(method: String, params: [String: Any] = [:], id: String = UUID().uuidString) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            guard isRunning, let input else {
                continuation.finish(throwing: AgentFailure(message: startupError ?? "The Fritz agent is not running.")); return
            }
            do {
                var data = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params])
                data.append(10)
                pending[id] = continuation
                try input.write(contentsOf: data)
            } catch {
                pending.removeValue(forKey: id)
                continuation.finish(throwing: error)
            }
        }
    }

    public func request<T: Decodable>(_ method: String, params: [String: Any] = [:], as: T.Type = T.self) async throws -> T {
        try JSONDecoder().decode(T.self, from: await requestData(method, params: params))
    }

    private func requestData(_ method: String, params: [String: Any]) async throws -> Data {
        let id = UUID().uuidString
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            for try await data in stream(method: method, params: params, id: id) {
                try Task.checkCancellation()
                let event = try JSONDecoder().decode(AgentEvent.self, from: data)
                if event.type == "result",
                   let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let result = object["result"] {
                    return try JSONSerialization.data(withJSONObject: result)
                }
            }
            throw AgentFailure(message: "The agent returned no result.")
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
    }

    public func hasPendingRequest(_ id: String) -> Bool {
        pending[id] != nil && process?.isRunning == true
    }

    /// Replies to a call from a still-active chat on the same private pipe.
    public func replyToHostTool(requestID: String, callID: String, result: [String: Any]) throws {
        guard hasPendingRequest(requestID), let input else { throw CancellationError() }
        let payload = try JSONSerialization.data(withJSONObject: result)
        let reply = payload.count <= 65_536 ? result : ["error": "The browser tool result was too large."]
        var data = try JSONSerialization.data(withJSONObject: [
            "id": UUID().uuidString, "method": "chat.toolResult",
            "params": ["requestId": requestID, "toolCallId": callID, "result": reply],
        ])
        data.append(10)
        try input.write(contentsOf: data)
    }

    public func cancel(_ id: String, waitForCompletion: Bool = false) {
        if !waitForCompletion {
            pending.removeValue(forKey: id)?.finish(throwing: CancellationError())
        }
        guard let input else { return }
        if var data = try? JSONSerialization.data(withJSONObject: ["id": UUID().uuidString, "method": "cancel", "params": ["requestId": id]]) {
            data.append(10); try? input.write(contentsOf: data)
        }
    }

    private func receive(_ data: Data, generation: UUID) {
        guard generation == self.generation,
              let event = try? JSONDecoder().decode(AgentEvent.self, from: data),
              let continuation = pending[event.id] else { return }
        if event.type == "error" {
            pending.removeValue(forKey: event.id)
            continuation.finish(throwing: AgentFailure(message: event.message ?? "The agent request failed."))
        } else if event.type == "cancelled" {
            pending.removeValue(forKey: event.id)?.finish(throwing: CancellationError())
        } else {
            continuation.yield(data)
            if event.type == "result" { pending.removeValue(forKey: event.id)?.finish() }
        }
    }

    private func disconnected(generation: UUID) {
        guard generation == self.generation else { return }
        process = nil; input = nil; isRunning = false
        startupError = "The Fritz agent disconnected. Restart it to continue."
        finishPending(startupError!)
    }
    private func finishPending(_ message: String) {
        let continuations = pending.values
        pending.removeAll()
        for continuation in continuations { continuation.finish(throwing: AgentFailure(message: message)) }
    }
}

extension AgentClient: IntegrationTransport {
    public func integrationRequest(path: String, method: String, body: Data?) async throws -> Data {
        var params: [String: Any] = ["path": path, "method": method]
        if let body { params["body"] = try JSONSerialization.jsonObject(with: body) }
        return try await requestData("whatsapp.request", params: params)
    }
}
