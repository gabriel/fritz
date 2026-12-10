#if !FRITZ_CHROMIUM
import AppKit
import ApplicationServices
import WebKit

@MainActor
enum WebKitPageReader {
    // AppKit returns an opaque remote object for WebKit's content. Obtain a
    // client-side AX handle for this exact view via a public relationship on
    // our own application. Restore the relationship before yielding to AppKit.
    private static func element(for view: WKWebView) -> AXUIElement? {
        let app = NSApplication.shared
        let previous = app.accessibilityLinkedUIElements()
        app.setAccessibilityLinkedUIElements([view])
        defer { app.setAccessibilityLinkedUIElements(previous) }
        let host = AXUIElementCreateApplication(getpid())
        guard let links = attribute(host, "AXLinkedUIElements") as? [AXUIElement], links.count == 1 else { return nil }
        return links[0]
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func document(in view: AXUIElement) -> AXUIElement? {
        var level = [view]
        for _ in 0..<6 {
            var children: [AXUIElement] = []
            for node in level {
                // A cold remote proxy can time out while WebKit registers its
                // tree. Return to the main run loop between bounded attempts.
                AXUIElementSetMessagingTimeout(node, 0.15)
                guard let role = attribute(node, "AXRole") as? String else { continue }
                if role == "AXWebArea" { return node }
                children += (attribute(node, "AXChildren") as? [AXUIElement] ?? []).prefix(12)
            }
            guard !children.isEmpty, children.count <= 32 else { return nil }
            level = children
        }
        return nil
    }

    private static func documentURL(_ url: URL) -> URL? {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        if components?.path.isEmpty == true { components?.path = "/" }
        return components?.url
    }

    static func read(_ view: WKWebView, origin: URL, documentIsCurrent: () -> Bool) async -> [String: Any] {
        guard let url = view.url, let expected = websiteOrigin(origin), websiteOrigin(url) == expected else {
            return ["error": "The tab left the referenced website. Mention it again to grant access."]
        }

        // macOS enforces Accessibility trust on the WebKit process boundary,
        // including for an app inspecting its own WKWebView.
        guard AXIsProcessTrusted() else {
            return ["error": "To read this WebKit tab, allow Fritz in System Settings → Privacy & Security → Accessibility, then retry."]
        }

        // WebKit vends its remote document while attached to a window. A
        // background tab can be detached from the sidebar's representable.
        let frame = view.frame
        let host: NSWindow?
        if view.superview == nil && view.window == nil {
            host = NSWindow(contentRect: frame.isEmpty ? NSRect(x: 0, y: 0, width: 800, height: 600) : frame,
                            styleMask: .borderless, backing: .buffered, defer: false)
            host?.contentView = view
        } else {
            host = nil
        }
        defer {
            if let host, host.contentView === view, view.window === host {
                host.contentView = nil
                view.frame = frame
            }
        }

        guard let root = element(for: view) else {
            return ["error": "macOS could not access the referenced web view."]
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while !Task.isCancelled && ContinuousClock.now < deadline && documentIsCurrent() && view.url == url {
            if let area = document(in: root), let areaURL = attribute(area, "AXURL") as? URL,
               documentURL(areaURL) == documentURL(url) {
                var snapshot = Snapshot()
                var nodes: [[String: Any]] = []
                await snapshot.visit(area, depth: 0, deadline: deadline, into: &nodes)
                guard documentIsCurrent(), view.url == url, !Task.isCancelled,
                      let current = document(in: root), CFEqual(current, area),
                      attribute(current, "AXURL") as? URL == areaURL else { break }
                return ["snapshot_id": UUID().uuidString, "url": url.absoluteString, "title": String((view.title ?? "").prefix(512)),
                        "nodes": nodes, "truncated": snapshot.partial]
            }
            try? await Task.sleep(for: .milliseconds(75))
        }
        return ["error": "The web document changed or its accessibility tree is unavailable. Try reading the tab again."]
    }

    @MainActor
    private struct Snapshot {
        var emitted = 0
        var partial = false
        var visited = 0
        var bytes = 0

        static let roles = ["AXButton": "button", "AXCheckBox": "checkbox", "AXRadioButton": "radio",
                            "AXSwitch": "switch", "AXLink": "link", "AXComboBox": "combobox",
                            "AXPopUpButton": "combobox", "AXTextField": "textbox", "AXTextArea": "textbox",
                            "AXSlider": "slider", "AXDisclosureTriangle": "disclosure", "AXTab": "tab"]

        mutating func bounded(_ text: String) -> String {
            var prefix = text.utf8.prefix(512)
            if prefix.endIndex != text.utf8.endIndex { partial = true }
            while !prefix.isEmpty && String.Index(prefix.endIndex, within: text.unicodeScalars) == nil {
                prefix = prefix.dropLast()
            }
            return String(decoding: prefix, as: UTF8.self)
        }

        mutating func visit(_ node: AXUIElement, depth: Int, deadline: ContinuousClock.Instant, into nodes: inout [[String: Any]], skipStaticText: Bool = false) async {
            AXUIElementSetMessagingTimeout(node, 0.15)
            visited += 1
            if visited.isMultiple(of: 16) { await Task.yield() }
            guard depth < 48, let role = attribute(node, "AXRole") as? String else { partial = true; return }
            if depth > 0 && role == "AXWebArea" { partial = true; return }
            func fact(_ value: Any) -> [String: Any] { ["value": value, "source": "accessibility"] }
            var entry: [String: Any]?
            var descendants: [[String: Any]] = []
            defer {
                if var entry {
                    if !descendants.isEmpty { entry["children"] = descendants }
                    nodes.append(entry)
                } else {
                    nodes.append(contentsOf: descendants)
                }
            }
            var isLeaf = role == "AXStaticText"
            var skipChildText = skipStaticText
            if role == "AXHeading" || role == "AXStaticText" {
                if role == "AXStaticText" && skipStaticText { return }
                guard attribute(node, "AXEditableAncestor") == nil else { return }
                let text = attribute(node, role == "AXHeading" ? "AXTitle" : "AXValue") as? String ?? ""
                if !text.isEmpty {
                    var block: [String: Any] = ["role": fact(role == "AXHeading" ? "heading" : "text"), "text": bounded(text)]
                    if role == "AXHeading", let level = attribute(node, "AXValue") as? Int {
                        block["level"] = min(6, max(1, level))
                    }
                    entry = block
                    skipChildText = true
                }
            } else if let control = Self.roles[role] {
                let title = attribute(node, "AXTitle") as? String ?? ""
                let label = title.isEmpty ? attribute(node, "AXDescription") as? String ?? "" : title
                var states: [String: Any] = [:]
                if let enabled = attribute(node, "AXEnabled") as? Bool { states["disabled"] = fact(!enabled) }
                // WebKit may answer false for optional attributes even when
                // the control does not advertise support for that state.
                var names: CFArray?
                AXUIElementCopyAttributeNames(node, &names)
                let supported = Set(names as? [String] ?? [])
                for (key, name) in [("AXExpanded", "expanded"), ("AXSelected", "selected"), ("AXRequired", "required")]
                    where supported.contains(key) {
                    if let value = attribute(node, key) as? Bool { states[name] = fact(value) }
                }
                if ["checkbox", "radio", "switch"].contains(control), let value = attribute(node, "AXValue") as? Int {
                    if value == 2 { states["checked"] = fact("mixed") }
                    else if value == 0 || value == 1 { states["checked"] = fact(value == 1) }
                }
                entry = ["role": fact(control), "name": fact(bounded(label)), "states": states]
                isLeaf = control != "link" || !label.isEmpty
            } else if role == "AXGroup" || role == "AXList" || role == "AXTable" {
                // Editable groups can expose the field contents as descendant text.
                guard attribute(node, "AXEditableAncestor") == nil else { return }
                entry = ["role": fact(String(role.dropFirst(2)).lowercased())]
            }
            if let nodeData = entry {
                guard let size = try? JSONSerialization.data(withJSONObject: nodeData).count,
                      bytes + size + 16 <= 40_000 else {
                    partial = true
                    entry = nil
                    return
                }
                bytes += size + 16  // Allow for array separators and the children key.
                emitted += 1
            }
            if isLeaf { return }
            var count = 0
            let status = AXUIElementGetAttributeValueCount(node, kAXChildrenAttribute as CFString, &count)
            guard status == .success else {
                if status != .attributeUnsupported && status != .noValue { partial = true }
                return
            }
            guard count > 0 else { return }
            let limit = min(count, 512)
            if limit < count { partial = true }
            var result: CFArray?
            guard AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, limit, &result) == .success,
                  let children = result as? [AXUIElement] else { partial = true; return }
            for child in children {
                guard !Task.isCancelled, ContinuousClock.now < deadline, visited < 750,
                      emitted < 250, bytes < 32_000 else { partial = true; return }
                await visit(child, depth: depth + 1, deadline: deadline, into: &descendants, skipStaticText: skipChildText)
            }
        }
    }
}

#endif
