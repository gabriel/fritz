import Foundation
import FreefallCore
import Fritz

enum ComputerTool: String, CaseIterable, Sendable {
    case inspect = "inspect_window"
    case press = "press_control"
    case set = "set_field"

    @MainActor
    func execute(_ details: String?, in window: ComputerWindow,
                 approve: (IntegrationApproval) async -> Bool) async -> [String: Any] {
        guard let details, details.utf8.count <= 24_128,
              let args = try? JSONDecoder().decode([String: String].self, from: Data(details.utf8)) else {
            return ["error": "Invalid window tool arguments."]
        }
        do {
            try Task.checkCancellation()
            if self == .inspect {
                guard args.isEmpty else { return ["error": "Inspect the shared window without arguments."] }
                let page = try await window.inspect()
                try Task.checkCancellation()
                return ["window": window.title, "items": page.items, "truncated": page.truncated]
            }

            guard let id = args["id"], id.utf8.count <= 48, args.count == (self == .press ? 1 : 2),
                  self == .press || (args["text"].map(Self.validText) ?? false) else {
                return ["error": "Use an inspected control ID. For set_field include 1–4000 characters of plain text."]
            }
            let request = try await window.proposal(self, id: id, text: args["text"])
            try Task.checkCancellation()
            guard await approve(request.approval) else {
                await window.decline()
                return ["error": "Window action declined. Do not attempt more changes this turn."]
            }
            try Task.checkCancellation()
            try await window.apply(request)
            if self == .set { return ["valueVerified": true] }
            return ["pressed": true, "next": "Inspect the window again to verify the effect."]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    private static func validText(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.count <= 4000 && text.unicodeScalars.allSatisfy {
            $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0)
        }
    }
}

/// A single locally chosen window. The actor owns all live AX references.
/// Only bounded descriptions and one-use identifiers cross the chat boundary.
actor ComputerWindow: Identifiable {
    nonisolated let id = UUID()
    nonisolated let title: String

    struct State {
        let snapshot: ElementSnapshot
        let label: String
        let value: String?
        let action: ComputerTool?
    }

    /// Bind re-reading and acting to the same live control. There is no
    /// by-name lookup, coordinate fallback or new target supplied by the model.
    struct Control {
        let state: State
        let read: () -> State?
        let perform: (String?) -> Bool
    }

    struct Scan {
        var controls: [Control] = []
        var truncated = false
    }

    struct Page: Sendable {
        var items: [[String: String]] = []
        var truncated: Bool
    }

    struct Proposal: Sendable {
        let id: String
        let tool: ComputerTool
        let text: String?
        let approval: IntegrationApproval
    }

    private let available: @Sendable () -> Bool
    private let scan: @Sendable () throws -> Scan
    private var table = ElementTableStore<Control>(capacity: 1)
    private var revision = UUID()
    private var declined = false

    init(title: String, available: @escaping @Sendable () -> Bool, scan: @escaping @Sendable () throws -> Scan) {
        self.title = title
        self.available = available
        self.scan = scan
    }

    private func checkAccess() throws {
        try Task.checkCancellation()
        guard available() else {
            table.removeAll()
            throw AgentFailure(message: "The shared window or Accessibility access is unavailable. Share the window again.")
        }
        // A slow app can block the preceding AX queries while the user stops.
        try Task.checkCancellation()
    }

    fileprivate func inspect() throws -> Page {
        table.removeAll()
        try checkAccess()
        let result = try scan()
        try checkAccess()
        let entries = result.controls.compactMap { control -> ElementEntry<Control>? in
            let state = control.state
            let snapshot = state.snapshot
            guard snapshot.frame.count == 4,
                  snapshot.frame.allSatisfy({ $0.isFinite && abs($0) < 10_000_000 }) else { return nil }
            let rect = snapshot.frame.map(Int.init)
            let info = AXElementInfo(role: snapshot.role, title: state.label,
                                     x: rect[0], y: rect[1], w: rect[2], h: rect[3])
            return ElementEntry(info: info, actionable: state.action != nil, snapshot: snapshot, ref: control)
        }
        // The approval identifies the control by name. Ambiguous names are
        // read-only, including matches beyond the model's result limit.
        var names: [ComputerTool: [String: Int]] = [:]
        for entry in entries {
            let state = entry.ref.state
            if let tool = state.action { names[tool, default: [:]][state.label, default: 0] += 1 }
        }
        let (numbered, cut) = ElementOrdering.numbered(entries, limit: 80)
        revision = UUID()
        var page = Page(truncated: cut || result.truncated)
        var offered: [ElementEntry<Control>] = []
        var bytes = 0
        for entry in numbered {
            let state = entry.ref.state
            var item = ["role": state.snapshot.role, "label": state.label]
            if let value = state.value, !value.isEmpty {
                item["value"] = String(value.unicodeScalars.prefix(state.action == .set ? 4000 : 1000))
                if item["value"] != value { page.truncated = true }
            }
            if !declined, state.snapshot.enabled, !state.label.isEmpty,
               let n = entry.info.n, let tool = state.action, names[tool]?[state.label] == 1 {
                item["id"] = "\(revision.uuidString).\(n)"
                item["action"] = tool == .press ? "press" : "set"
            }
            bytes += try JSONEncoder().encode(item).count + 1
            guard bytes <= 52_000 else {
                page.truncated = true
                break
            }
            page.items.append(item)
            if item["id"] != nil { offered.append(entry) }
        }
        _ = table.add(offered)
        return page
    }

    private func target(_ tool: ComputerTool, id: String) throws -> Control {
        try checkAccess()
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard !declined, parts.count == 2, parts[0] == revision.uuidString,
              let n = Int(parts[1]), String(n) == parts[1], let latest = table.latest,
              let entry = table.lookup(table: latest, n: n), entry.ref.state.action == tool else {
            throw AgentFailure(message: "Use a matching control ID from the latest window inspection.")
        }
        guard let fresh = entry.ref.read(), fresh.action == tool, fresh.snapshot.enabled,
              ElementCheck.changed(entry.snapshot, fresh.snapshot) == nil,
              fresh.label == entry.ref.state.label, fresh.value == entry.ref.state.value else {
            table.removeAll()
            throw AgentFailure(message: "The control is unavailable or changed. Inspect the shared window again.")
        }
        return entry.ref
    }

    fileprivate func proposal(_ tool: ComputerTool, id: String, text: String?) throws -> Proposal {
        let target = try target(tool, id: id)
        let label = target.state.label
        let approval = IntegrationApproval(
            title: tool == .press ? "Press “\(label)”?" : "Replace text in “\(label)”?",
            destination: title, content: text ?? "", action: tool == .press ? "Press" : "Replace Text")
        return Proposal(id: id, tool: tool, text: text, approval: approval)
    }

    fileprivate func decline() {
        declined = true
        table.removeAll()
    }

    fileprivate func apply(_ proposal: Proposal) throws {
        let control = try target(proposal.tool, id: proposal.id)
        table.removeAll()
        try checkAccess()
        guard control.perform(proposal.text) else {
            throw AgentFailure(message: "The app did not confirm the action. Inspect the window. Do not retry automatically.")
        }
        if let text = proposal.text {
            try checkAccess()
            guard control.read()?.value == text else {
                throw AgentFailure(message: "The field's new value could not be verified. Do not repeat the edit.")
            }
        }
    }
}
