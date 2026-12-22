import Foundation
import Fritz

private final class GoogleRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct GoogleAPI: Sendable {
    struct Token: Decodable {
        let access_token: String
        let expires_in: TimeInterval
        let refresh_token: String?
        let scope: String?
    }

    let session: URLSession

    init(configuration config: URLSessionConfiguration) {
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.httpShouldSetCookies = false
        session = URLSession(configuration: config, delegate: GoogleRedirectPolicy(), delegateQueue: nil)
    }

    private func request(_ request: URLRequest) async throws -> Data {
        do {
            try Task.checkCancellation()
            let (stream, response) = try await session.bytes(for: request)
            defer { stream.task.cancel() }
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: break
            case 400 where request.httpMethod == "POST", 401:
                throw AgentFailure(message: "Google rejected sign-in. Reconnect in Settings → Connected Apps.")
            case 400: throw AgentFailure(message: "Check the Google search or spreadsheet range.")
            case 403: throw AgentFailure(message: "Check Google permissions and enabled APIs in Google Cloud.")
            case 404: throw AgentFailure(message: "That Google item is unavailable to the connected account.")
            case 429: throw AgentFailure(message: "Google’s request limit was reached. Try again later.")
            default: throw AgentFailure(message: "Google could not complete the request. Try again later.")
            }
            var data = Data()
            for try await byte in stream {
                guard data.count < 2_097_152 else {
                    throw AgentFailure(message: "Google’s response exceeds 2 MB. Choose a smaller item or range.")
                }
                data.append(byte)
            }
            return data
        } catch {
            try Task.checkCancellation()
            // URL errors can include a private query. Never forward the original error.
            throw error as? AgentFailure ?? AgentFailure(message: "Could not reach Google. Check your connection.")
        }
    }

    func token(client: GoogleClient, grant: [String: String]) async throws -> Token {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        let fields = grant.merging(["client_id": client.client_id, "client_secret": client.client_secret]) { _, new in new }
        body.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = body.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let data = try await self.request(request)
        guard let token = try? JSONDecoder().decode(Token.self, from: data), !token.access_token.isEmpty else {
            throw AgentFailure(message: "Google did not return a valid access token. Connect again.")
        }
        return token
    }

    private func get(_ endpoint: String, _ query: [String: String], token: String) async throws -> Data {
        guard var url = URLComponents(string: endpoint) else { throw Self.invalidResponse }
        url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let destination = url.url else { throw Self.invalidResponse }
        var request = URLRequest(url: destination)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await self.request(request)
    }

    private static let invalidResponse = AgentFailure(message: "Google returned an unexpected response.")
    private let gmail = "https://gmail.googleapis.com/gmail/v1/users/me"
    private let drive = "https://www.googleapis.com/drive/v3"
    private let sheets = "https://sheets.googleapis.com/v4/spreadsheets"
    private typealias Object = [String: Any]

    private func json(_ endpoint: String, _ query: [String: String], token: String) async throws -> Object {
        let data = try await get(endpoint, query, token: token)
        guard let result = try? JSONSerialization.jsonObject(with: data) as? Object else { throw Self.invalidResponse }
        return result
    }

    func email(token: String, gmailEnabled: Bool) async throws -> String {
        let profile: Object
        if gmailEnabled {
            profile = try await json("\(gmail)/profile", ["fields": "emailAddress"], token: token)
        } else {
            let about = try await json("\(drive)/about", ["fields": "user(emailAddress)"], token: token)
            guard let user = about["user"] as? Object else { throw Self.invalidResponse }
            profile = user
        }
        guard let email = profile["emailAddress"] as? String, !email.isEmpty else { throw Self.invalidResponse }
        return email
    }

    enum Read {
        case gmail(String), message(String), drive(String), document(String), spreadsheet(String, range: String?)
    }

    func read(_ read: Read, token: String) async throws -> sending [String: Any] {
        let result: Object
        switch read {
        case .gmail(let query):
            let page = try await json("\(gmail)/messages", ["q": query, "maxResults": "5", "fields": "messages/id,nextPageToken"], token: token)
            let messages = page["messages"] as? [[String: String]] ?? []
            var matches: [Object] = []
            for message in messages.prefix(5) {
                let id = try Self.identifier(message["id"])
                matches.append(try await self.message(id, full: false, token: token))
            }
            result = ["messages": matches, "hasMore": page["nextPageToken"] != nil]
        case .message(let id):
            result = try await message(Self.identifier(id), full: true, token: token)
        case .drive(let query):
            let escaped = query.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            let page = try await json("\(drive)/files", [
                "q": "trashed = false and fullText contains '\(escaped)'",
                "fields": "nextPageToken,files(id,name,mimeType,modifiedTime,webViewLink)",
                "pageSize": "10", "supportsAllDrives": "true",
                "includeItemsFromAllDrives": "true",
            ], token: token)
            guard let files = page["files"] as? [Object] else { throw Self.invalidResponse }
            result = ["files": files, "hasMore": page["nextPageToken"] != nil]
        case .document(let file):
            let id = try Self.identifier(file)
            let data = try await get("\(drive)/files/\(id)/export", ["mimeType": "text/plain"], token: token)
            guard let text = String(data: data, encoding: .utf8) else { throw Self.invalidResponse }
            result = ["text": String(text.unicodeScalars.prefix(10_000)), "truncated": text.unicodeScalars.count > 10_000,
                      "sourceURL": "https://drive.google.com/open?id=\(id)"]
        case .spreadsheet(let file, let range):
            let id = try Self.identifier(file)
            let endpoint = "\(sheets)/\(id)"
            var sheet: Object
            if let range {
                guard let path = range.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
                      !path.isEmpty, range != ".", range != ".." else {
                    throw AgentFailure(message: "Supply a valid A1 range.")
                }
                sheet = try await json("\(endpoint)/values/\(path)", ["fields": "range,values"], token: token)
            } else {
                sheet = try await json(endpoint, ["fields": "properties/title,sheets/properties(title,gridProperties)"], token: token)
            }
            sheet["sourceURL"] = "https://docs.google.com/spreadsheets/d/\(id)/edit"
            result = sheet
        }
        // Leave space for the enclosing chat.toolResult envelope.
        guard try JSONSerialization.data(withJSONObject: result).count <= 60_000 else {
            throw AgentFailure(message: "Too much Google data for one result. Choose a smaller range or item.")
        }
        return result
    }

    private static func identifier(_ value: String?) throws -> String {
        guard let value, value.wholeMatch(of: /[a-zA-Z0-9_-]{1,256}/) != nil else {
            throw AgentFailure(message: "Supply a valid Google item ID.")
        }
        return value
    }

    private func message(_ id: String, full: Bool, token: String) async throws -> Object {
        let data = try await json("\(gmail)/messages/\(id)", [
            "format": full ? "full" : "metadata",
            "fields": full ? "snippet,payload" : "snippet,payload/headers",
        ], token: token)
        guard let payload = data["payload"] as? Object else { throw Self.invalidResponse }
        var result: Object = ["id": id, "sourceURL": "https://mail.google.com/mail/#all/\(id)"]
        for header in payload["headers"] as? [[String: String]] ?? [] {
            if let name = header["name"]?.lowercased(), ["from", "subject", "date"].contains(name) {
                result[name] = header["value"].map { String($0.prefix(400)) }
            }
        }
        result["excerpt"] = data["snippet"] as? String
        if full {
            if let body = Self.plainText(payload) {
                result["text"] = String(body.unicodeScalars.prefix(10_000))
                result["truncated"] = body.unicodeScalars.count > 10_000
            } else {
                result["notice"] = "Only the excerpt is available. No inline plain text was found."
            }
        }
        return result
    }

    private static func plainText(_ part: Object) -> String? {
        let headers = part["headers"] as? [[String: String]] ?? []
        guard (part["filename"] as? String ?? "").isEmpty, !headers.contains(where: {
            $0["name"]?.lowercased() == "content-disposition" && $0["value"]?.lowercased().hasPrefix("attachment") == true
        }) else { return nil }
        if part["mimeType"] as? String == "text/plain", let body = part["body"] as? Object,
           let encoded = body["data"] as? String {
            let base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            let padded = base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)
            if let data = Data(base64Encoded: padded) { return String(data: data, encoding: .utf8) }
        }
        for child in part["parts"] as? [Object] ?? [] {
            if let text = plainText(child) { return text }
        }
        return nil
    }
}
