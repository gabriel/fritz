import Foundation
import FritzChatCore
import Observation

public struct AgentFailure: LocalizedError {
    public let message: String
    public let canUse8BitKVCache: Bool?

    public init(message: String, canUse8BitKVCache: Bool? = nil) {
        self.message = message
        self.canUse8BitKVCache = canUse8BitKVCache
    }
    public var errorDescription: String? { message }
}

public struct AgentEvent: Decodable, Sendable {
    public let processId: Int32?
    public let contextTokens: Int?
    public let modelMemory: LocalModelMemory?
    public let localApiSocket: String?
    public let usedContextTokens: UInt64?
    public let estimated: Bool?
    public let progress: Double?
    public let canUse8BitKVCache: Bool?
    public let id: String
    public let type: String
    public let text: String?
    public let message: String?
    public let toolCallId: String?
    public let name: String?
    public let summary: String?
    public let details: String?
    public let historyDetails: String?
    public let folderInstructionPath: String?
    public let success: Bool?
    public let workerOutcome: String?
    public let corrected: Bool?
}

/// One app-owned process. Private pipes carry requests and credentials; stdout is protocol only.
@MainActor @Observable public final class AgentClient {
    public private(set) var isRunning = false
    public private(set) var startupError: String?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var pending: [String: AsyncThrowingStream<Data, Error>.Continuation] = [:]
    @ObservationIgnored private var reader: (any DispatchSourceRead)?
    @ObservationIgnored private var outputBuffer = Data()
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
            let source = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.receiveAvailableOutput(handle, generation: token)
                }
            }
            source.setCancelHandler { try? handle.close() }
            reader = source
            source.resume()
        } catch { startupError = error.localizedDescription }
    }

    public func stop() {
        generation = UUID()
        reader?.cancel()
        reader = nil
        outputBuffer.removeAll()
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
                var data = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params],
                                                      options: method == "cloudflare.deploy" ? [.withoutEscapingSlashes] : [])
                data.append(10)
                pending[id] = continuation
                try input.write(contentsOf: data)
            } catch {
                pending.removeValue(forKey: id)
                continuation.finish(throwing: error)
            }
        }
    }

    public func request<T: Decodable>(_ method: String, params: [String: Any] = [:], as: T.Type = T.self,
                                      id: String = UUID().uuidString) async throws -> T {
        try JSONDecoder().decode(T.self, from: await requestData(method, params: params, id: id))
    }

    private func requestData(_ method: String, params: [String: Any], id: String = UUID().uuidString) async throws -> Data {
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

    private func receiveAvailableOutput(_ handle: FileHandle, generation: UUID) {
        guard generation == self.generation else { return }
        let data = handle.availableData
        guard !data.isEmpty else {
            disconnected(generation: generation)
            return
        }
        outputBuffer.append(data)
        var consumed = outputBuffer.startIndex
        var delta: (id: String, text: String, original: Data?)?
        let decoder = JSONDecoder()
        func flushDelta() {
            guard let fragment = delta else { return }
            delta = nil
            if let original = fragment.original {
                pending[fragment.id]?.yield(original)
            } else if let data = try? JSONSerialization.data(withJSONObject: [
                "id": fragment.id, "type": "delta", "text": fragment.text,
            ]) {
                pending[fragment.id]?.yield(data)
            }
        }
        // Only join fragments already waiting in the pipe. The dispatch source wakes when data arrives.
        while let newline = outputBuffer[consumed...].firstIndex(of: 10) {
            let line = Data(outputBuffer[consumed..<newline])
            consumed = newline + 1
            guard let event = try? decoder.decode(AgentEvent.self, from: line) else {
                flushDelta()
                continue
            }
            if event.type == "delta", let text = event.text, pending[event.id] != nil {
                if delta?.id == event.id {
                    delta?.text.append(text)
                    delta?.original = nil
                } else {
                    flushDelta()
                    delta = (event.id, text, line)
                }
            } else {
                flushDelta()
                receive(event, data: line)
            }
        }
        outputBuffer.removeSubrange(..<consumed)
        flushDelta()
    }

    private func receive(_ event: AgentEvent, data: Data) {
        guard let continuation = pending[event.id] else { return }
        if event.type == "error" {
            pending.removeValue(forKey: event.id)
            continuation.finish(throwing: AgentFailure(
                message: event.message ?? "The agent request failed.",
                canUse8BitKVCache: event.canUse8BitKVCache
            ))
        } else if event.type == "cancelled" {
            pending.removeValue(forKey: event.id)?.finish(throwing: CancellationError())
        } else {
            continuation.yield(data)
            if event.type == "result" { pending.removeValue(forKey: event.id)?.finish() }
        }
    }

    private func disconnected(generation: UUID) {
        guard generation == self.generation else { return }
        reader?.cancel()
        reader = nil
        outputBuffer.removeAll()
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
