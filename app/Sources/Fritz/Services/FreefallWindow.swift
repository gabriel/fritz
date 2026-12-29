import AppKit
import ApplicationServices
import FreefallClient
import FreefallCore
import Fritz

/// The picker only lists apps locally. Resolve windows for the chosen process
/// on a background executor, then give each window its own isolated session.
struct FreefallApplication: Identifiable, Hashable, Sendable {
    let id: ProcessIdentity
    let name: String
    let bundleID: String?

    static var permissionHelp: String {
        let host = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Fritz"
        if #available(macOS 27.3, *) {
            return "In Privacy & Security → System & App Protection Override, click + and select \(host). Choose only the app you want to share."
        }
        if #available(macOS 27, *) {
            return "Allow \(host) in Privacy & Security → Device Control & Data Access, then refresh."
        }
        return "Allow \(host) in Privacy & Security → Accessibility, then refresh."
    }

    @MainActor static var running: [Self] {
        NSWorkspace.shared.runningApplications.compactMap { app -> Self? in
            guard app.activationPolicy == .regular, !app.isTerminated,
                  app.processIdentifier != getpid(), let name = app.localizedName,
                  !PasswordManagers.matches(bundleID: app.bundleIdentifier, appName: name, title: nil),
                  let id = ProcessIdentity.of(app.processIdentifier) else { return nil }
            return Self(id: id, name: name, bundleID: app.bundleIdentifier)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @concurrent func windows() async throws -> [ComputerWindow] {
        guard AXPermission.trusted else {
            throw AgentFailure(message: Self.permissionHelp)
        }
        guard id.pid != getpid(), ProcessIdentity.stillBound(id, current: .of(id.pid)) else {
            throw AgentFailure(message: "Refresh and choose a running app.")
        }
        let app = AXNode.application(pid: id.pid)
        AXUIElementSetMessagingTimeout(app.element, 0.3)
        // With access to only some apps, global trust alone doesn't mean this
        // app will answer. Distinguish a failed lookup from zero open windows.
        guard let nodes = app.attr(kAXWindowsAttribute) as? [AXUIElement] else {
            throw AgentFailure(message: "Couldn’t read windows in \(name). Check access to this app in Privacy & Security, then refresh.")
        }
        var results: [ComputerWindow] = []
        for (index, element) in nodes.prefix(64).enumerated() {
            try Task.checkCancellation()
            let node = AXNode(element)
            AXUIElementSetMessagingTimeout(node.element, 0.1)
            guard let title = node.optionalAttribute(kAXTitleAttribute, missing: "") else { continue }
            let window = FreefallWindow(app: self, handle: AXContainer(node.element), title: title)
            guard window.available() else { continue }
            let label = window.title.isEmpty ? "Untitled" : window.title
            let display = nodes.count > 1 ? "\(index + 1). \(label)" : label
            results.append(ComputerWindow(title: "\(FreefallWindow.clean(name)) — \(FreefallWindow.clean(display, limit: 160))",
                                          available: window.available, scan: window.scan))
        }
        return results
    }

    static func canRead(role: String, subrole: String?, protected: Bool?, hidden: Bool?) -> Bool {
        guard !role.isEmpty, let subrole, protected == false, hidden == false else { return false }
        return !ElementContext.isSecure(role: role, subrole: subrole)
    }

    static func isEnabled(role: String, status: AXError, value: Bool?) -> Bool {
        // TextEdit's document area omits AXEnabled. The independent AXValue
        // writability check still has to succeed before offering an edit.
        if status == .attributeUnsupported { return role == kAXTextAreaRole }
        return status == .success && value == true
    }
}

private extension AXNode {
    /// Freefall's convenience getters also default on timeouts. Only a
    /// genuinely absent optional attribute can use the default here.
    func optionalAttribute<T>(_ key: String, missing: T) -> T? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, key as CFString, &value) {
        case .success: return value as? T
        case .attributeUnsupported, .noValue: return missing
        default: return nil
        }
    }

    var readable: Bool {
        FreefallApplication.canRead(role: role, subrole: optionalAttribute(kAXSubroleAttribute, missing: ""),
                                    protected: optionalAttribute("AXProtectedContent", missing: false),
                                    hidden: optionalAttribute("AXHidden", missing: false))
    }
}

private struct FreefallWindow: Sendable {
    let app: FreefallApplication
    let handle: AXContainer
    let title: String

    static func clean(_ string: String, limit: Int = 120) -> String {
        String(string.unicodeScalars.prefix(limit).filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func available() -> Bool {
        let window = AXNode(handle.element)
        return AXPermission.trusted && ProcessIdentity.stillBound(app.id, current: .of(app.id.pid))
            && window.pid == app.id.pid && window.role == kAXWindowRole && window.readable
            && window.optionalAttribute(kAXTitleAttribute, missing: "") == title
            && window.optionalAttribute(kAXMinimizedAttribute, missing: false) == false
            && !PasswordManagers.matches(bundleID: app.bundleID, appName: app.name, title: title)
    }

    /// Freefall's app-wide table includes other windows. Traverse only the
    /// chosen subtree, pruning secure containers before reading any values.
    func scan() throws -> ComputerWindow.Scan {
        guard let frame = AXNode(handle.element).frame, !frame.isEmpty else {
            throw AgentFailure(message: "This window does not expose a readable frame.")
        }
        let limit = 400
        let deadline = ContinuousClock.now + .seconds(2)
        var result = ComputerWindow.Scan()
        var queue = [(AXNode(handle.element), 0)]
        var index = 0
        while index < queue.count {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else {
                result.truncated = true
                break
            }
            let (node, depth) = queue[index]
            index += 1
            AXUIElementSetMessagingTimeout(node.element, 0.08)
            if depth > 0 {
                guard eligible(node) else { continue }
                if let state = read(node, frame: frame) {
                    result.controls.append(.init(state: state, read: {
                        guard eligible(node), let bounds = AXNode(handle.element).frame else { return nil }
                        return read(node, frame: bounds)
                    }, perform: { value in
                        if let value { return node.set(kAXValueAttribute, value as CFString) }
                        return node.perform(kAXPressAction)
                    }))
                }
            }
            var count = 0
            guard AXUIElementGetAttributeValueCount(node.element, kAXChildrenAttribute as CFString, &count) == .success,
                  count > 0 else { continue }
            if depth >= 16 || count > limit - queue.count { result.truncated = true }
            guard depth < 16, queue.count < limit else { continue }
            var values: CFArray?
            let status = AXUIElementCopyAttributeValues(node.element, kAXChildrenAttribute as CFString,
                                                        0, min(count, limit - queue.count), &values)
            guard status == .success, let children = values as? [AXUIElement] else {
                result.truncated = true
                continue
            }
            queue.append(contentsOf: children.map { (AXNode($0), depth + 1) })
        }
        guard !result.controls.isEmpty else {
            throw AgentFailure(message: "No accessible controls or text were found. Complete this step in the app.")
        }
        return result
    }

    private func eligible(_ node: AXNode) -> Bool {
        guard node.pid == app.id.pid, let parent = node.attr(kAXWindowAttribute) else { return false }
        return CFEqual(parent, handle.element) && node.readable
    }

    private func read(_ node: AXNode, frame: CGRect) -> ComputerWindow.State? {
        let role = node.role
        let press = ["AXButton", "AXCheckBox", "AXRadioButton", "AXDisclosureTriangle", "AXLink"].contains(role)
        let field = ["AXTextField", "AXSearchField", "AXTextArea"].contains(role)
        guard press || field || ["AXStaticText", "AXHeading", "AXPopUpButton"].contains(role),
              let bounds = node.frame, !bounds.isEmpty, frame.intersects(bounds),
              let snapshot = ElementReader.snapshot(node), snapshot.role == role,
              snapshot.pid == app.id.pid else { return nil }
        let name = ElementContext.name(title: node.title, label: node.label,
            placeholder: node.string(kAXPlaceholderValueAttribute) ?? "", help: node.string(kAXHelpAttribute) ?? "")
        var label = Self.clean(name)
        if label.isEmpty, role == "AXTextArea" { label = "Text area" }
        // Keep one extra scalar to detect an overlong value without retaining
        // whole documents in the control table or offering to replace them.
        let value = node.value.map { String($0.unicodeScalars.prefix(4001)) }
        guard !label.isEmpty || value?.isEmpty == false else { return nil }
        var action: ComputerTool?
        var enabled: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(node.element, kAXEnabledAttribute as CFString, &enabled)
        if !label.isEmpty, FreefallApplication.isEnabled(role: role, status: status, value: enabled as? Bool) {
            if press, node.actions.contains(kAXPressAction) {
                action = .press
            } else if field, let value, value.unicodeScalars.count <= 4000, node.isSettable(kAXValueAttribute) {
                action = .set
            }
        }
        return .init(snapshot: snapshot, label: label, value: value, action: action)
    }
}
