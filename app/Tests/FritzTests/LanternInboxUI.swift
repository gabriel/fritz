import AppKit
import ApplicationServices
import XCTest
@testable import FritzApp

private struct InboxScenario: Decodable {
    let actions: [String]
    let title, description, github, linear: String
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
        _ = try element("AXButton", "Start in Chat", enabled: true)
        try press("Decline")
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
        let field = "Comment or review"
        let duration = "gabriel/lantern-fritz-demo#2"
        let packing = "gabriel/lantern-fritz-demo#4"
        let question = "Does a walk from 23:55 to 00:10 show 15 minutes?"
        let feedback = "Keep both maps on the list."
        try fill(field, with: feedback, sheet: 1)
        try select(duration, sheet: 1)
        _ = try element("AXLink", duration, sheet: 1)
        let other = try element("AXTextField", field, sheet: 1)
        XCTAssertEqual(other.attribute("AXValue") ?? "", "")
        try press("View REL-7 in Linear", sheet: 1, role: "AXLink")
        _ = try element("AXStaticText", "REL-7", sheet: 2)
        _ = try element("AXHeading", "[Lantern demo] Bug · Westbound walks show a negative duration", sheet: 2)
        try press("Done", sheet: 2)
        try fill(field, with: question, sheet: 1)
        try select(packing, sheet: 1)
        _ = try element("AXLink", packing, sheet: 1)
        let draft = try element("AXTextField", field, sheet: 1)
        XCTAssertEqual(draft.attribute("AXValue") ?? "", feedback)

        try fill("Search pull requests", with: "no matching Lantern work", sheet: 1)
        _ = try element("AXStaticText", "No matching pull requests", sheet: 1)
        try press("Clear search", sheet: 1)
        try select(duration, sheet: 1)
        _ = try element("AXLink", duration, sheet: 1)
        let restored = try element("AXTextField", field, sheet: 1)
        XCTAssertEqual(restored.attribute("AXValue") ?? "", question)
        try fill("Search pull requests", with: "  rel-11  ", sheet: 1)
        _ = try element("AXButton", "Clear search", sheet: 1)
        try wait("only #4 matching the pasted issue key") {
            guard let view = surface(1) else { return false }
            return view.find("AXStaticText", packing) != nil && view.find("AXStaticText", duration) == nil
        }
        try press("Clear search", sheet: 1)
        _ = try element("AXStaticText", duration, sheet: 1)
        try press("All Open", sheet: 1, role: "AXMenuButton")
        try press("Review Requested", sheet: 1, role: "AXMenuItem")
        _ = try element("AXStaticText", "No matching pull requests", sheet: 1)
        try press("Review Requested", sheet: 1, role: "AXMenuButton")
        try press("Assigned", sheet: 1, role: "AXMenuItem")
        _ = try element("AXStaticText", duration, sheet: 1)
        try select(packing, sheet: 1)
        _ = try element("AXLink", packing, sheet: 1)
        let filtered = try element("AXTextField", field, sheet: 1)
        XCTAssertEqual(filtered.attribute("AXValue") ?? "", feedback)
        try fill(field, with: "   ", sheet: 1)
        try wait("whitespace-only feedback to disable posting") {
            surface(1)?.find("AXButton", "Post Comment")?.attribute("AXEnabled") == false
        }
    }

    func review(_ scenario: InboxScenario) throws {
        try openInbox()
        try resolveFollowUp()
        try press("Snoozed")
        try select(Self.assignment)
        try press("Unsnooze")
        try press("Open")
        try select(Self.assignment)
        try press("View Pull Request")
        _ = try element("AXLink", "gabriel/lantern-fritz-demo#4", sheet: 1)
        _ = try element("AXStaticText", "Passing", sheet: 1)
        _ = try element("AXButton", "Unassign Me", sheet: 1)
        try comparePulls()
        let review = try element("AXMenuButton", "Review", sheet: 1)
        XCTAssertEqual(review.attribute("AXEnabled"), false, "Authors cannot review their own work")
        try press("View REL-8 in Linear", sheet: 1, role: "AXLink")
        _ = try element("AXStaticText", "REL-8", sheet: 2)
        try press("Done", sheet: 2)
        try press("View REL-11 in Linear", sheet: 1, role: "AXLink")
        _ = try element("AXStaticText", "REL-11", sheet: 2)
        let bug = "[Lantern demo] Bug · Pasted gear loses its checkboxes"
        _ = try element("AXHeading", bug, sheet: 2)
        try press("Edit Issue…", sheet: 2)
        try fill(bug, with: bug + " (unsaved)", sheet: 3)
        try press("Cancel", sheet: 3)
        _ = try element("AXHeading", bug, sheet: 2)
        try press("Add Comment…", sheet: 2)
        try fill("Comment", with: scenario.linear, sheet: 3, role: "AXTextArea")
        _ = try element("AXButton", "Post Comment", sheet: 3, enabled: true)
        if scenario.actions.contains("linear") {
            try press("Post Comment", sheet: 3)
            _ = try element("AXStaticText", scenario.linear, sheet: 2)
        } else {
            try press("Cancel", sheet: 3)
        }
        try press("Done", sheet: 2)
        try fill("Comment or review", with: scenario.github, sheet: 1)
        _ = try element("AXButton", "Post Comment", sheet: 1, enabled: true)
        _ = try element("AXLink", "gabriel/lantern-fritz-demo#4", sheet: 1)
        if scenario.actions.contains("github") {
            try press("Post Comment", sheet: 1)
            _ = try element("AXStaticText", "Comment posted.", sheet: 1)
        }
        try press("Done", sheet: 1)
        try press("Mark as Read")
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
        _ = try element("AXHeading", "Create Issue in Linear?")
        _ = try element("AXStaticText", "rel-me · REL · Rel-me")
        _ = try element("AXStaticText", preview)
        try press(scenario.actions.contains("issue") ? "Create Issue" : "Decline")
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
            try $0.review(scenario)
            try $0.propose(scenario, root: root)
        }
    }
}
