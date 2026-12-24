import Foundation
import Synchronization

/// The serial queue exclusively owns the Rust session, including destruction.
/// Joining a cancelled native worker never blocks the main actor.
final class NativeRuntime: @unchecked Sendable {
    let catalog: [LocalModel]
    private let queue = DispatchQueue(label: "dev.fritz.FitzRoy.inference", qos: .userInitiated)
    private var session: OpaquePointer?

    init() throws {
        let data = Data(String(cString: fitz_roy_catalog()).utf8)
        catalog = try JSONDecoder().decode([LocalModel].self, from: data).sorted { $0.size < $1.size }
        session = fitz_roy_create()
    }

    deinit {
        // Requests retain self through the end of the synchronous call.
        if let session { fitz_roy_destroy(session) }
    }

    private final class Context: Sendable {
        let continuation: AsyncThrowingStream<ModelEvent, Error>.Continuation
        let cancelled = Mutex(false)

        init(_ continuation: AsyncThrowingStream<ModelEvent, Error>.Continuation) {
            self.continuation = continuation
        }

        func receive(_ data: Data) {
            do {
                let event = try JSONDecoder().decode(ModelEvent.self, from: data)
                if event.type == .error {
                    throw ChatFailure(event.message ?? "Local inference failed.")
                }
                continuation.yield(event)
            } catch {
                continuation.finish(throwing: error)
            }
        }
    }

    @MainActor
    func run(_ request: ModelRequest, receive: (ModelEvent) throws -> Void) async throws {
        try Task.checkCancellation()
        let (stream, continuation) = AsyncThrowingStream<ModelEvent, Error>.makeStream()
        let context = Context(continuation)
        defer { context.cancelled.withLock { $0 = true } }
        try await withTaskCancellationHandler {
            enqueue(request, context: context)
            for try await event in stream {
                try Task.checkCancellation()
                try receive(event)
            }
            try Task.checkCancellation()
        } onCancel: {
            context.cancelled.withLock { $0 = true }
        }
    }

    private func enqueue(_ request: ModelRequest, context: Context) {
        queue.async { [self] in
            do {
                guard let session else { throw CancellationError() }
                let data = try JSONEncoder().encode(request)
                data.withUnsafeBytes { buffer in
                    fitz_roy_request(
                        session, buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count,
                        Unmanaged.passUnretained(context).toOpaque(),
                        { pointer, bytes, count in
                            let context = Unmanaged<Context>.fromOpaque(pointer).takeUnretainedValue()
                            context.receive(Data(bytes: bytes, count: count))
                        },
                        { pointer in
                            Unmanaged<Context>.fromOpaque(pointer).takeUnretainedValue().cancelled.withLock { $0 }
                        }
                    )
                }
                context.continuation.finish()
            } catch {
                context.continuation.finish(throwing: error)
            }
        }
    }

    func shutdown() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if let session { fitz_roy_destroy(session) }
                session = nil
                continuation.resume()
            }
        }
    }
}
