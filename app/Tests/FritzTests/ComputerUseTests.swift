import ApplicationServices
import Fritz
import Synchronization
import XCTest
@testable import FritzApp

/// A mutable app field whose contents, lifetime and edit behavior are
/// independent of the chat's approval and reference tracking.
private final class FieldFixture: Sendable {
    struct Field {
        var available = true
        var label = "Trip title"
        var value = "Before"
        var acceptsValue = true
        var writes: [String] = []
    }

    let field = Mutex(Field())

    func window() -> ComputerWindow {
        ComputerWindow(title: "Notes — Trip", available: { self.field.withLock { $0.available } }) {
            ComputerWindow.Scan(controls: [.init(state: self.read(), read: { self.read() }, perform: { text in
                guard let text else { return false }
                self.field.withLock {
                    $0.writes.append(text)
                    if $0.acceptsValue { $0.value = text }
                }
                return true
            })])
        }
    }

    private func read() -> ComputerWindow.State {
        field.withLock { current in
            .init(snapshot: .init(role: "AXTextField", name: current.label, frame: [2, 4, 40, 12],
                                  enabled: true, pid: 42),
                  label: current.label, value: current.value, action: .set)
        }
    }
}

@MainActor final class ComputerUseTests: XCTestCase {
    /// Only the PID launched here may be queried. Never prompt for access or
    /// target an existing app, even if another FixtureApp is already running.
    func testFreefallFixtureWindowAccess() async throws {
        guard let scratch = ProcessInfo.processInfo.environment["FRITZ_APP_SWIFT_BUILD"] else {
            throw XCTSkip("Run the mise Swift suite to build Freefall's test app.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: scratch + "-freefall/debug/FixtureApp")
        process.environment = [:]
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        let deadline = ContinuousClock.now + .seconds(8)
        var fixture: FreefallApplication?
        while process.isRunning, fixture == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            fixture = FreefallApplication.running.first { $0.id.pid == process.processIdentifier }
        }
        let app = try XCTUnwrap(fixture)
        guard AXIsProcessTrusted() else {
            do {
                _ = try await app.windows()
                XCTFail("Window lookup should require Accessibility access")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("Privacy & Security"))
                if #available(macOS 27.3, *) {
                    XCTAssertTrue(error.localizedDescription.contains("System & App Protection Override"))
                } else if #available(macOS 27, *) {
                    XCTAssertTrue(error.localizedDescription.contains("Device Control & Data Access"))
                } else {
                    XCTAssertTrue(error.localizedDescription.contains("Accessibility"))
                }
            }
            print("Freefall fixture found. macOS denied Accessibility access without prompting.")
            return
        }
        var selected: ComputerWindow?
        while process.isRunning, selected == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            selected = try await app.windows().first { $0.title.hasSuffix("FixtureApp") }
        }
        let window = try XCTUnwrap(selected)
        func inspectControls() async throws -> [[String: String]] {
            let result = await ComputerTool.inspect.execute("{}", in: window) { _ in false }
            return try XCTUnwrap(result["items"] as? [[String: String]])
        }
        let controls = try await inspectControls()
        let field = try XCTUnwrap(controls.first { $0["action"] == "set" }?["id"])
        let edit = await ComputerTool.set.execute(#"{"id":"\#(field)","text":"Trip"}"#, in: window) {
            $0.content == "Trip" && $0.destination == window.title
        }
        XCTAssertEqual(edit["valueVerified"] as? Bool, true)
        let updated = try await inspectControls()
        let search = try XCTUnwrap(updated.first { $0["label"] == "Search" && $0["action"] == "press" }?["id"])
        let press = await ComputerTool.press.execute(#"{"id":"\#(search)"}"#, in: window) {
            $0.title.contains("Search") && $0.destination == window.title
        }
        XCTAssertEqual(press["pressed"] as? Bool, true)
        let results = try await inspectControls()
        XCTAssertTrue(results.contains { $0["value"] == "Results for Trip" || $0["label"] == "Results for Trip" })
    }

    func testFreefallPrunesSecureHiddenAndUnreadableSubtrees() {
        func readable(_ role: String = "AXTextField", subrole: String? = "",
                      protected: Bool? = false, hidden: Bool? = false) -> Bool {
            FreefallApplication.canRead(role: role, subrole: subrole, protected: protected, hidden: hidden)
        }
        XCTAssertTrue(readable())
        XCTAssertFalse(readable("AXSecureTextField"))
        XCTAssertFalse(readable(subrole: "AXSecureTextField"))
        XCTAssertFalse(readable("AXGroup", protected: true))
        XCTAssertFalse(readable(hidden: true))
        XCTAssertFalse(readable(""))
        XCTAssertFalse(readable(subrole: nil))
        XCTAssertFalse(readable(protected: nil))
        XCTAssertFalse(readable(hidden: nil))
    }

    func testTextEditMayOmitEnabledButDisabledAndUnresponsiveControlsStayReadOnly() {
        func enabled(_ role: String, _ status: AXError, _ value: Bool? = nil) -> Bool {
            FreefallApplication.isEnabled(role: role, status: status, value: value)
        }
        XCTAssertTrue(enabled("AXTextArea", .attributeUnsupported))
        XCTAssertTrue(enabled("AXButton", .success, true))
        XCTAssertFalse(enabled("AXTextArea", .success, false))
        XCTAssertFalse(enabled("AXTextArea", .success))
        XCTAssertFalse(enabled("AXTextArea", .cannotComplete))
        XCTAssertFalse(enabled("AXTextArea", .noValue))
        XCTAssertFalse(enabled("AXTextField", .attributeUnsupported))
        XCTAssertFalse(enabled("AXButton", .attributeUnsupported))
    }

    private func inspect(_ window: ComputerWindow) async throws -> [String: String] {
        let result = await ComputerTool.inspect.execute("{}", in: window) { _ in
            XCTFail("Inspecting the selected window should not ask for a write")
            return false
        }
        let items = try XCTUnwrap(result["items"] as? [[String: String]])
        return try XCTUnwrap(items.first)
    }

    func testBoundedInspectionCannotAddressOmittedOrAmbiguousControls() async throws {
        let window = ComputerWindow(title: "Trip", available: { true }) {
            var scan = ComputerWindow.Scan()
            for index in 0..<90 {
                let label = switch index {
                case 0, 89: "Duplicate"
                case 1, 2: "Search"
                default: "Title \(index)"
                }
                let button = index == 1
                let state = ComputerWindow.State(
                    snapshot: .init(role: button ? "AXButton" : "AXTextField", name: label,
                                    frame: [0, Double(index * 20), 100, 18], enabled: true, pid: 42),
                    label: label, value: button ? nil : String(repeating: "\\", count: 4000),
                    action: button ? .press : .set)
                scan.controls.append(.init(state: state, read: { state }, perform: { _ in false }))
            }
            return scan
        }
        let result = await ComputerTool.inspect.execute("{}", in: window) { _ in false }
        let items = try XCTUnwrap(result["items"] as? [[String: String]])
        XCTAssertEqual(result["truncated"] as? Bool, true)
        XCTAssertLessThan(try JSONSerialization.data(withJSONObject: result).count, 65_536)
        XCTAssertEqual(items.first?["label"], "Duplicate")
        XCTAssertNil(items.first?["id"])
        XCTAssertEqual(items.filter { $0["label"] == "Search" }.compactMap { $0["action"] }, ["press", "set"])
        let reference = try XCTUnwrap(items.compactMap { $0["id"] }.first)
        let revision = try XCTUnwrap(reference.split(separator: ".").first)
        for number in [1, items.count + 1, 81] {
            let denied = await ComputerTool.set.execute(#"{"id":"\#(revision).\#(number)","text":"After"}"#,
                                                        in: window) { _ in
                XCTFail("An unoffered control reached approval")
                return false
            }
            XCTAssertNotNil(denied["error"])
        }
    }

    func testOnlyLatestControlCanAcceptAnApprovedEditOnce() async throws {
        let fixture = FieldFixture()
        let window = fixture.window()
        let first = try await inspect(window)
        let second = try await inspect(window)
        let stale = try XCTUnwrap(first["id"])
        let current = try XCTUnwrap(second["id"])
        func unexpected(_ approval: IntegrationApproval) -> Bool {
            XCTFail("Unexpected proposal \(approval.title)")
            return false
        }
        let edit = #"{"id":"\#(current)","text":"After"}"#
        for (tool, details) in [(ComputerTool.press, #"{"id":"\#(current)"}"#),
                                (.set, #"{"id":"\#(stale)","text":"After"}"#),
                                (.set, #"{"id":"\#(current)","text":"After","pid":"42"}"#)] {
            let denied = await tool.execute(details, in: window, approve: unexpected)
            XCTAssertNotNil(denied["error"])
        }
        let result = await ComputerTool.set.execute(edit, in: window) { proposal in
            XCTAssertTrue(proposal.title.contains("Trip title"))
            XCTAssertEqual(proposal.destination, "Notes — Trip")
            XCTAssertEqual(proposal.content, "After")
            XCTAssertTrue(fixture.field.withLock { $0.writes.isEmpty })
            return true
        }
        XCTAssertEqual(result["valueVerified"] as? Bool, true)
        let repeated = await ComputerTool.set.execute(edit, in: window, approve: unexpected)
        XCTAssertNotNil(repeated["error"])
        XCTAssertEqual(fixture.field.withLock { $0.writes }, ["After"])
    }

    func testChangeOrRevocationDuringApprovalPreventsWriting() async throws {
        for change in ["label", "contents", "access"] {
            let fixture = FieldFixture()
            let window = fixture.window()
            let item = try await inspect(window)
            let id = try XCTUnwrap(item["id"])
            var reviewed = false
            let result = await ComputerTool.set.execute(#"{"id":"\#(id)","text":"After"}"#, in: window) { _ in
                reviewed = true
                fixture.field.withLock {
                    switch change {
                    case "label": $0.label = "Other field"
                    case "contents": $0.value = "A newer draft"
                    default: $0.available = false
                    }
                }
                return true
            }
            XCTAssertTrue(reviewed, change)
            XCTAssertNotNil(result["error"], change)
            XCTAssertTrue(fixture.field.withLock { $0.writes.isEmpty }, change)
        }
    }

    func testDeclineLeavesReadOnlyAccessForRemainderOfTurn() async throws {
        let fixture = FieldFixture()
        let window = fixture.window()
        let before = try await inspect(window)
        let id = try XCTUnwrap(before["id"])
        let result = await ComputerTool.set.execute(#"{"id":"\#(id)","text":"After"}"#, in: window) { _ in false }
        XCTAssertNotNil(result["error"])
        let after = try await inspect(window)
        XCTAssertEqual(after["value"], "Before")
        XCTAssertNil(after["id"])
        XCTAssertTrue(fixture.field.withLock { $0.writes.isEmpty })
    }

    func testReadBackFailureDoesNotClaimOrRepeatAnEdit() async throws {
        let fixture = FieldFixture()
        fixture.field.withLock { $0.acceptsValue = false }
        let window = fixture.window()
        let item = try await inspect(window)
        let id = try XCTUnwrap(item["id"])
        let result = await ComputerTool.set.execute(#"{"id":"\#(id)","text":"After"}"#, in: window) { _ in true }
        XCTAssertNotNil(result["error"])
        XCTAssertNil(result["valueVerified"])
        XCTAssertEqual(fixture.field.withLock { $0.writes }, ["After"])
    }
}
