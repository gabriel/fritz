import Foundation
import Fritz

/// Desktop API requests never follow redirects or share the browser's cookies or credentials.
struct APITransport: Sendable {
    let session: URLSession

    init(configuration: URLSessionConfiguration) {
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 50
        session = URLSession(configuration: configuration, delegate: RejectAPIRedirects(), delegateQueue: nil)
    }

    func fetch(_ request: URLRequest, service: String, audio: Bool = false) async throws -> Data {
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: break
            case 401, 403:
                throw AgentFailure(message: "\(service) denied access. Check your permissions and quota.")
            case 429:
                throw AgentFailure(message: "\(service) reached its request limit. Try again later.")
            default:
                throw AgentFailure(message: "\(service) rejected the request. Check your input or try again later.")
            }
            if audio, !["audio/mpeg", "audio/mp3"].contains(response.mimeType) {
                throw AgentFailure(message: "\(service) did not return MP3 audio.")
            }
            let limit = (audio ? 16 : 2) * 1_048_576
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else {
                    throw AgentFailure(message: "\(service) returned too much data. Try a shorter request.")
                }
                data.append(byte)
            }
            guard !data.isEmpty else { throw AgentFailure(message: "\(service) returned an empty response.") }
            return data
        } catch {
            try Task.checkCancellation()
            // Neither server messages nor URL errors (which can include queries) leave the transport.
            throw error as? AgentFailure ?? AgentFailure(message: "Could not reach \(service). Check your connection.")
        }
    }
}

final class RejectAPIRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
