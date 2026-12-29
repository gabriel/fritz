import Foundation

enum BrowserPageAction: String {
    case read = "read_page"
    case inspect = "inspect_page"
    case click = "click_element"
    case fill = "fill_field"
}

/// Both engines evaluate the same fixed function in an isolated main-frame world.
/// Only the synchronous dispatch phase may click or fill. A cancelled wait can
/// never leave a page timer behind that performs the operation later.
@MainActor
enum BrowserTools {
    private static let source: String? = {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "BrowserTools", withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    static func run(_ action: BrowserPageAction, origin: URL, session: String,
                    element: String, value: String, cursor: String, reveal: String,
                    isCurrent: () -> Bool, evaluate: (String) async -> String?) async -> [String: Any] {
        guard let source, action != .read else {
            return ["error": "The browser tools resource is unavailable. Reinstall Fritz."]
        }
        let token = UUID().uuidString
        let blocked = ["status": "blocked", "error": "The tab is unavailable or changed. Inspect it again."]
        let unknown = ["status": "unknown", "error": "The action may have run. Check the page before taking any further action."]
        func evaluatePhase(_ phase: String) async -> [String: Any]? {
            guard !Task.isCancelled, isCurrent() else { return nil }
            let arguments = [
                "phase": phase, "action": action.rawValue, "origin": origin.absoluteString,
                "session": session, "token": token, "elementID": element,
                "value": phase == "probe" ? "" : value, "cursor": cursor, "reveal": reveal
            ]
            guard let data = try? JSONEncoder().encode(arguments),
                  let result = await evaluate("(\(source)\n)(\(String(decoding: data, as: UTF8.self)))"),
                  !Task.isCancelled, isCurrent() else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(result.utf8))) as? [String: Any]
        }

        if action == .inspect {
            return await evaluatePhase("inspect") ?? blocked
        }
        guard let probe = await evaluatePhase("probe") else { return blocked }
        guard probe["ready"] as? Bool == true else { return probe }
        do {
            // Sample again even in background tabs where animation frames can be throttled.
            try await Task.sleep(for: .milliseconds(80))
        } catch { return blocked }
        guard !Task.isCancelled, isCurrent() else { return blocked }
        guard let result = await evaluatePhase("dispatch") else { return unknown }
        guard result["performed"] as? Bool == true else { return result }
        do {
            // Give site event handlers time to accept, normalize or undo the edit.
            try await Task.sleep(for: .milliseconds(250))
        } catch { return unknown }
        return await evaluatePhase("verify") ?? unknown
    }
}
