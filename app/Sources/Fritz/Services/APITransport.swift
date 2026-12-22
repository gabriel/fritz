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

    static func request(_ endpoint: String, parameter: String? = nil, query: String = "") throws -> URLRequest {
        guard var components = URLComponents(string: endpoint), components.scheme == "https",
              components.host != nil else { throw AgentFailure(message: "Invalid API endpoint.") }
        if let parameter {
            components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: parameter, value: query)]
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw AgentFailure(message: "Invalid API query.") }
        var request = URLRequest(url: url)
        request.setValue("Fritz/1.0 (https://github.com/gabriel/fritz)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    static func isMP3(_ data: Data) -> Bool {
        data.starts(with: "ID3".utf8) || (data.count > 2 && data[0] == 0xff && data[1] & 0xe0 == 0xe0)
    }

    static func saveAudio(_ data: Data, kind: String, directory: URL) throws -> URL {
        let file = directory.appendingPathComponent("Fritz \(kind) \(UUID().uuidString).mp3")
        do { try data.write(to: file, options: .withoutOverwriting) }
        catch { throw AgentFailure(message: "Audio generated but could not be saved. Check Downloads access. Do not retry automatically.") }
        return file
    }

    enum Response {
        case json, mp3, encodedMP3

        var byteLimit: Int {
            switch self {
            case .json: 2 * 1_048_576
            case .mp3: 16 * 1_048_576
            case .encodedMP3: 22 * 1_048_576
            }
        }
    }

    func fetch(_ request: URLRequest, service: String, response expected: Response = .json) async throws -> Data {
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
            if expected == .mp3, !["audio/mpeg", "audio/mp3", "application/octet-stream"].contains(response.mimeType) {
                throw AgentFailure(message: "\(service) did not return MP3 audio.")
            }
            let limit = expected.byteLimit
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else {
                    throw AgentFailure(message: "\(service) returned too much data. Try a shorter request.")
                }
                data.append(byte)
            }
            guard !data.isEmpty else { throw AgentFailure(message: "\(service) returned an empty response.") }
            if expected == .mp3, !Self.isMP3(data) { throw AgentFailure(message: "\(service) did not return MP3 audio.") }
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
