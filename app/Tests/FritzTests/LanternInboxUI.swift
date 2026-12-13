import AppKit
import ApplicationServices
import XCTest
@testable import FritzApp

private struct InboxScenario: Decodable {
    let actions: [String]
    let title, description: String
}

private struct UIError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private extension AXUIElement {
    func attribute<T>(_ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    var children: [AXUIElement] { attribute("AXChildren") ?? [] }
    var role: String { attribute("AXRole") ?? "" }

    func find(_ role: String, _ label: String, depth: Int = 24) -> AXUIElement? {
        if self.role == role,
           ["AXDescription", "AXTitle", "AXValue", "AXPlaceholderValue"].contains(where: {
               (attribute($0) as String?) == label
           }) { return self }
        if depth > 0 {
            for child in children {
                if let result = child.find(role, label, depth: depth - 1) { return result }
            }
        }
        return nil
    }

    func set(_ key: String, _ value: CFTypeRef) throws {
        guard AXUIElementSetAttributeValue(self, key as CFString, value) == .success else {
            throw UIError("Could not set \(key) on \(role)")
        }
    }
}

/// Uses only the AX tree of the process launched by this test. Never sends global input.
@MainActor
private struct InboxWindow {
    let process: Process

    func surface(_ depth: Int) -> AXUIElement? {
        let app = AXUIElementCreateApplication(process.processIdentifier)
        guard let windows: [AXUIElement] = app.attribute("AXWindows"),
              var view = windows.first(where: { ($0.attribute("AXIdentifier") as String?) == "main" }) else { return nil }
        for _ in 0..<depth {
            guard let sheet = view.children.first(where: { $0.role == "AXSheet" }) else { return nil }
            view = sheet
        }
        return view.children.contains { $0.role == "AXSheet" } ? nil : view
    }

    func wait(_ step: String, until condition: () -> Bool) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        repeat {
            guard process.isRunning else { throw UIError("Fritz quit during \(step)") }
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.15)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw UIError("Timed out waiting for \(step)")
    }

    func element(_ role: String, _ label: String, sheet: Int = 0, enabled: Bool = false) throws -> AXUIElement {
        var result: AXUIElement?
        try wait("\(role) ‘\(label)’ at sheet depth \(sheet)") {
            result = surface(sheet)?.find(role, label)
            guard let result else { return false }
            return !enabled || result.attribute("AXEnabled") == true
        }
        return try XCTUnwrap(result)
    }

    func press(_ label: String, sheet: Int = 0, role: String = "AXButton") throws {
        let control = try element(role, label, sheet: sheet, enabled: true)
        guard AXUIElementPerformAction(control, kAXPressAction as CFString) == .success else {
            throw UIError("Could not press \(label)")
        }
    }

    func select(_ text: String, sheet: Int = 0) throws {
        var node = try element("AXStaticText", text, sheet: sheet)
        while node.role != "AXRow" {
            guard let parent: CFTypeRef = node.attribute("AXParent"), CFGetTypeID(parent) == AXUIElementGetTypeID() else {
                throw UIError("No row for \(text)")
            }
            node = parent as! AXUIElement
        }
        try node.set("AXSelected", kCFBooleanTrue)
    }

    func fill(_ label: String, with value: String, sheet: Int, role: String = "AXTextField") throws {
        let field = try element(role, label, sheet: sheet)
        try field.set("AXFocused", kCFBooleanTrue)
        try wait("focus in \(label)") { field.attribute("AXFocused") == true }
        try field.set("AXValue", value as CFString)
        try wait("text in \(label)") { field.attribute("AXValue") == value }
    }

    static let assignment = "gabriel/lantern-fritz-demo#4 · Assigned to you"

    func openInbox() throws {
        try select("Inbox")
        _ = try element("AXHeading", "Inbox")
        _ = try element("AXStaticText", "Linear · rel-me")
        _ = try element("AXStaticText", "GitHub · gabriel")
    }

    static let followUp = "Review REL-13 preview acceptance criteria before the next hike."

    func chooseSource(_ name: String) throws {
        try press("Source", role: "AXPopUpButton")
        try press(name, role: "AXMenuItem")
        try wait("source filter \(name)") {
            guard let picker = surface(0)?.find("AXPopUpButton", name) else { return false }
            return !picker.children.contains { $0.role == "AXMenu" }
        }
    }

    func captureFollowUp() throws {
        try chooseSource("GitHub")
        try press("History")
        _ = try element("AXStaticText", "No resolved requests")
        try press("New Request")
        try fill("Request", with: Self.followUp, sheet: 1)
        try press("Save for Later", sheet: 1, role: "AXCheckBox")
        try press("Save Request", sheet: 1)
        _ = try element("AXPopUpButton", "All Sources")
        _ = try element("AXStaticText", Self.followUp)
        try chooseSource("GitHub")
        _ = try element("AXStaticText", "gabriel/lantern-fritz-demo#2 · Assigned to you")
        XCTAssertNil(surface(0)?.find("AXStaticText", Self.followUp))
    }

    func resolveFollowUp() throws {
        try chooseSource("Fritz")
        try select(Self.followUp)
        _ = try element("AXButton", "Message Fritz", enabled: true)
        try press("Decline", role: "AXLink")
        _ = try element("AXStaticText", "No open requests")
        try press("History")
        _ = try element("AXStaticText", Self.followUp)
        try chooseSource("GitHub")
        _ = try element("AXStaticText", "No resolved requests")
        try chooseSource("All Sources")
    }

    func snooze() throws {
        try openInbox()
        try select(Self.assignment)
        try press("Snooze", role: "AXMenuButton")
        try press("For One Hour", role: "AXMenuItem")
        try wait("assignment leaving Open") {
            guard let view = surface(0), view.find("AXHeading", "Inbox") != nil else { return false }
            return view.find("AXStaticText", Self.assignment) == nil
        }
        try press("Snoozed")
        _ = try element("AXStaticText", Self.assignment)
        try captureFollowUp()
    }

    func comparePulls() throws {
        let duration = "gabriel/lantern-fritz-demo#2"
        let packing = "gabriel/lantern-fritz-demo#4"
        try select("GitHub · gabriel")
        try select(duration)
        try press("Message Fritz")
        _ = try element("AXStaticText", duration, sheet: 1)
        try fill("Message Fritz", with: "Check the duration calculation.", sheet: 1)
        _ = try element("AXButton", "Open in Chat", sheet: 1, enabled: true)
        try press("Cancel", sheet: 1)
        try select(packing)
        try press("Message Fritz")
        _ = try element("AXStaticText", packing, sheet: 1)
        try press("Cancel", sheet: 1)
        try fill("Search pull requests", with: "no matching Lantern work", sheet: 0)
        _ = try element("AXStaticText", "No matching pull requests")
        try press("Clear search")
        try fill("Search pull requests", with: "  rel-11  ", sheet: 0)
        try wait("only #4 matching the pasted issue key") {
            guard let view = surface(0) else { return false }
            return view.find("AXStaticText", packing) != nil && view.find("AXStaticText", duration) == nil
        }
        try press("Clear search")
        try press("All Open", role: "AXMenuButton")
        try press("Review Requested", role: "AXMenuItem")
        _ = try element("AXStaticText", "No matching pull requests")
        try press("Review Requested", role: "AXMenuButton")
        try press("Assigned", role: "AXMenuItem")
        _ = try element("AXStaticText", duration)
        _ = try element("AXStaticText", packing)
    }

    func review() throws {
        try openInbox()
        try resolveFollowUp()
        try press("Snoozed")
        try select(Self.assignment)
        try press("Unsnooze", role: "AXLink")
        try press("Open")
        try select(Self.assignment)
        try press("Mark as Read", role: "AXLink")
        try press("History")
        _ = try element("AXStaticText", Self.assignment)
        try press("Open")
        _ = try element("AXStaticText", "gabriel/lantern-fritz-demo#2 · Assigned to you")
        XCTAssertNil(surface(0)?.find("AXStaticText", Self.assignment))
    }

    func propose(_ scenario: InboxScenario, root: URL) throws {
        try press("New Request")
        try fill("Request", with: "Create an issue on REL to preview the Lantern packing list before export.", sheet: 1)
        try press("Start Request", sheet: 1)
        try openInbox()
        let preview = scenario.title + "\n\n" + scenario.description
        try select(preview)
        try press("Review Linear change", role: "AXLink")
        _ = try element("AXHeading", "Create Issue in Linear?", sheet: 1)
        _ = try element("AXStaticText", "rel-me · REL · Rel-me", sheet: 1)
        _ = try element("AXStaticText", preview, sheet: 1)
        try press(scenario.actions.contains("issue") ? "Create Issue" : "Decline", sheet: 1)
        try wait("model receipt") { FileManager.default.fileExists(atPath: root.appending(path: "receipt").path) }
    }
}

@MainActor final class LanternInboxUI: XCTestCase {
    func testTriageReviewAndPlan() async throws {
        try exercise()
    }

    private func exercise() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["FRITZ_INBOX_UI_DIR"] else {
            throw XCTSkip("Run mise eval-inbox-ui.")
        }
        guard AXIsProcessTrusted() else { throw UIError("Allow Accessibility for the terminal running this eval.") }
        let root = URL(fileURLWithPath: path)
        let scenario = try JSONDecoder().decode(InboxScenario.self, from: Data(contentsOf: root.appending(path: "scenario.json")))
        try AppDatabase(directory: root).set(GitHubIntegration.Scope(repositories: [1493309370]), for: "githubScope.2669")
        func launch(_ run: (InboxWindow) throws -> Void) throws {
            let process = Process()
            let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            process.executableURL = checkout.appending(path: "dist/Fritz.app/Contents/MacOS/Fritz")
            process.arguments = ["-ApplePersistenceIgnoreState", "YES"]
            var child = env.filter { ["HOME", "PATH", "TMPDIR"].contains($0.key) }
            child["FRITZ_DATA_DIR"] = path
            child["FRITZ_MODELS_DIR"] = root.appending(path: "models").path
            process.environment = child
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            defer {
                if process.isRunning {
                    _ = NSRunningApplication(processIdentifier: process.processIdentifier)?.terminate()
                    for _ in 0..<50 where process.isRunning { Thread.sleep(forTimeInterval: 0.1) }
                    if process.isRunning { process.terminate() }
                }
                process.waitUntilExit()
            }
            try run(InboxWindow(process: process))
        }
        try launch { try $0.snooze() }
        try launch {
            try $0.review()
            try $0.comparePulls()
            try $0.openInbox()
            try $0.propose(scenario, root: root)
        }
    }
}
