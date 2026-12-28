import Foundation
#if SWIFT_PACKAGE
@testable import FritzApp
#endif

/// The WebKit XCTest and the Chromium fixture app run these same interactions
/// against real documents. Read the fixture's own state to detect wrong clicks.
@MainActor
struct BrowserToolScenarios {
    typealias JSON = [String: Any]
    let tool: @MainActor (BrowserPageAction, String, String, String, String) async -> JSON
    let evaluate: @MainActor (String) async throws -> String

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String, line: Int = #line) { description = "Browser fixture line \(line) — \(message)" }
    }

    private func check(_ condition: Bool, _ message: String, line: Int = #line) throws {
        if !condition { throw Failure(message, line: line) }
    }

    private func setPage(_ html: String) async throws {
        let encoded = try JSONEncoder().encode(html)
        _ = try await evaluate("""
            document.body.innerHTML = \(String(decoding: encoded, as: UTF8.self));
            document.body.dataset.hit = '';
            window.scrollTo(0, 0);
            'ready'
            """)
    }

    private func inspect(cursor: String = "", reveal: String = "") async throws -> JSON {
        let result = await tool(.inspect, "", "", cursor, reveal)
        guard result["nodes"] != nil else { throw Failure(result["error"] as? String ?? "Missing observation") }
        return result
    }

    private func nodes(_ tree: JSON) -> [JSON] {
        let children = (tree["nodes"] ?? tree["children"]) as? [JSON] ?? []
        return children.flatMap { [$0] + nodes($0) }
    }

    private func named(_ label: String, in tree: JSON) throws -> JSON {
        guard let node = nodes(tree).first(where: { ($0["name"] as? [String: String])?["value"] == label }) else {
            throw Failure("Missing \(label)")
        }
        return node
    }

    private func state(_ name: String, of node: JSON) -> Any? {
        (node["states"] as? [String: JSON])?[name]?["value"]
    }

    private func ref(_ label: String, in tree: JSON) throws -> String {
        guard let id = try named(label, in: tree)["ref"] as? String else { throw Failure("Missing ref for \(label)") }
        return id
    }

    @discardableResult
    private func click(_ id: String, expecting status: String) async throws -> JSON {
        let result = await tool(.click, id, "", "", "")
        try check(result["status"] as? String == status, "Expected \(status), got \(result)")
        return result
    }

    func run() async throws {
        try await groupedTargets()
        try await inspectLongPages()
        try await editingAndStates()
        try await obstructions()
    }

    private func groupedTargets() async throws {
        try await setPage("""
            <table>
              <tr><th>Market Square</th><td><button onclick="document.body.dataset.hit += 'A'">Edit</button></td></tr>
              <tr><th id="row">North Shore</th><td><button id="edit" onclick="document.body.dataset.hit += 'B'">Edit</button></td></tr>
            </table>
            <a id="link" href="#old" onclick="document.body.dataset.hit += 'C'; return false">Details</a>
            """)
        let tree = try await inspect()
        let north = try ref("Edit", in: named("North Shore", in: tree))
        try check(north != ref("Edit", in: named("Market Square", in: tree)), "Rows shared a ref")
        try await click(north, expecting: "dispatched")
        try await click(north, expecting: "blocked")
        let updated = try await inspect()
        let recycled = try ref("Edit", in: named("North Shore", in: updated))
        _ = try await evaluate("document.getElementById('row').textContent = 'West Lake'")
        try await click(recycled, expecting: "blocked")
        _ = try await evaluate("document.getElementById('link').href = '#changed'")
        try await click(ref("Details", in: updated), expecting: "blocked")
        let replacement = try await ref("Edit", in: named("West Lake", in: inspect()))
        _ = try await evaluate("document.getElementById('edit').outerHTML = document.getElementById('edit').outerHTML")
        try await click(replacement, expecting: "blocked")
        try await check(evaluate("document.body.dataset.hit") == "B", "Wrong row, new destination, or duplicate action")

        try await setPage("""
            <div role="row"><span id="owner">First</span>
              <input type="checkbox" aria-label="Select"
                     onclick="document.body.dataset.hit += 'x'; document.getElementById('owner').textContent = 'Second'">
            </div>
            """)
        let reused = try await ref("Select", in: inspect())
        try await click(reused, expecting: "unknown")
        try await check(evaluate("document.body.dataset.hit") == "x", "Retried an ambiguous click")
    }

    private func inspectLongPages() async throws {
        for count in [36, 37, 100] {
            let labels = (1...count).map { "Action \($0)" }
            try await setPage(labels.map {
                "<button style='display:block;height:36px' onclick='document.body.dataset.hit = this.textContent'>\($0)</button>"
            }.joined())
            let first = try await inspect()
            try check(first["truncated"] as? Bool == (count > 36), "Incorrect truncation for \(count) controls")
            let last = labels[count - 1]
            let final = try named(last, in: first)
            try check(state("offscreen", of: final) as? Bool == true, "Missing offscreen state")
            var result = first
            var found: [String] = []
            repeat {
                let names = nodes(result).filter { $0["ref"] != nil }.compactMap { ($0["name"] as? [String: String])?["value"] }
                try check(!names.isEmpty && names.count <= 36 && found.count < count, "Invalid inspection window")
                found += names
                guard let cursor = result["next_cursor"] as? String else { break }
                result = try await inspect(cursor: cursor)
            } while true
            try check(found.count == count && Set(found) == Set(labels), "Omitted or duplicated controls")
            if count == 100 {
                let tree = try await inspect()
                let old = try ref(last, in: tree)
                try await click(old, expecting: "blocked")
                let revealed = try await inspect(reveal: old)
                try await click(old, expecting: "blocked")
                try await click(ref(last, in: revealed), expecting: "dispatched")
                try await check(evaluate("document.body.dataset.hit") == last, "Reveal failed or activated the wrong control")
                let partial = try await inspect()
                guard let cursor = partial["next_cursor"] as? String else { throw Failure("Missing continuation") }
                _ = try await evaluate("document.body.prepend('Changed'); 'changed'")
                let stale = await tool(.inspect, "", "", cursor, "")
                try check(stale["status"] as? String == "blocked", "Walked an obsolete cursor")
            }
        }
        try await setPage("<p>" + String(repeating: "a", count: 6600) + "</p>")
        try await check(inspect()["truncated"] as? Bool == true, "Text clipping was silent")
        try await setPage(String(repeating: "<div></div>", count: 1250) + "<button>Finish</button>")
        let incomplete = try await inspect()
        guard let cursor = incomplete["next_cursor"] as? String else { throw Failure("Traversal stopped silently") }
        try check(incomplete["truncated"] as? Bool == true, "Traversal claimed a complete page")
        _ = try await ref("Finish", in: inspect(cursor: cursor))
    }

    private func editingAndStates() async throws {
        try await setPage("""
            <fieldset><legend>Delivery</legend>
              <span id="street">Street</span><span id="ship">Shipping</span><span id="secret" hidden>hidden-marker</span>
              <input id="note" aria-labelledby="ship street ship secret" value="field-marker">
              <label for="clear">Comment</label><textarea id="clear" oninput="queueMicrotask(() => this.value = '')">text-marker</textarea>
            </fieldset>
            <input type="checkbox" aria-label="Pickup"><input type="checkbox" aria-label="Mail" checked>
            <input type="checkbox" aria-label="Mixed" id="mixed">
            <button disabled>Unavailable</button><button role="checkbox">Unknown</button>
            <input type="submit" value="Save preferences">
            <div contenteditable>editor-marker</div><div role="textbox">custom-marker</div>
            <button style="width:0;height:0;padding:0;border:0;overflow:hidden">zero-marker</button>
            <iframe srcdoc="<button>frame-marker</button>"></iframe>
            <form><input type="password" value="password-marker"><button>Sign in</button></form>
            <input autocomplete="one-time-code" aria-label="SMS"><input autocomplete="cc-number" aria-label="Payment">
            """)
        _ = try await evaluate("document.getElementById('mixed').indeterminate = true; 'mixed'")
        let tree = try await inspect()
        let serialized = String(decoding: try JSONSerialization.data(withJSONObject: tree), as: UTF8.self)
        try check(!serialized.contains("-marker"), "Exposed a private or hidden value")
        _ = try ref("Save preferences", in: tree)
        try check(tree["handoff"] as? Bool == true && !serialized.contains("SMS") &&
                  !serialized.contains("Payment") && !serialized.contains("Sign in"), "Offered a protected action")
        try check(named("Unavailable", in: tree)["ref"] == nil, "Disabled control had an action")
        try check(state("checked", of: named("Pickup", in: tree)) as? Bool == false, "Lost unchecked state")
        try check(state("checked", of: named("Mail", in: tree)) as? Bool == true, "Lost checked state")
        try check(state("checked", of: named("Mixed", in: tree)) as? String == "mixed", "Lost mixed state")
        try check(state("checked", of: named("Unknown", in: tree)) == nil, "Invented a state")
        let note = try ref("Shipping Street", in: named("Delivery", in: tree))
        let filled = await tool(.fill, note, "user-marker", "", "")
        try check(filled["accepted"] as? Bool == true && filled["status"] as? String == "verified", "Fill unverified")
        try await check(evaluate("document.getElementById('note').value") == "user-marker", "Wrong field filled")
        let fresh = try await inspect()
        let cleared = try await tool(.fill, ref("Comment", in: fresh), "user-marker", "", "")
        try check(cleared["accepted"] as? Bool == false && cleared["status"] as? String == "dispatched", "Claimed cleared input")
        let details = try JSONSerialization.data(withJSONObject: [filled, fresh, cleared])
        try check(!String(decoding: details, as: UTF8.self).contains("user-marker"), "Echoed an input")
        let first = try await ref("Pickup", in: inspect())
        _ = try await evaluate("document.querySelector('input[type=checkbox]').checked = true; 'changed'")
        try await click(first, expecting: "blocked")
        let toggle = try await click(ref("Pickup", in: inspect()), expecting: "verified")
        try check((toggle["state"] as? [String: Bool])?["checked"] == false, "No evidence for checkbox change")
        try await check(evaluate("String(document.querySelector('input[type=checkbox]').checked)") == "false", "Wrong state")
    }

    private func obstructions() async throws {
        try await setPage("""
            <button id="behind" onclick="document.body.dataset.hit += 'x'"><span>Behind</span></button>
            <input id="ordinary" aria-label="Address">
            <div id="cover" hidden style="position:fixed;inset:0;background:white;z-index:10"></div>
            <dialog aria-label="Review"><button>Continue</button></dialog>
            """)
        let before = try await inspect()
        let behind = try ref("Behind", in: before)
        _ = try await evaluate("document.getElementById('cover').hidden = false; 'covered'")
        try await click(behind, expecting: "blocked")
        _ = try await evaluate("document.getElementById('cover').hidden = true; document.getElementById('ordinary').type = 'password'")
        let denied = try await tool(.fill, ref("Address", in: before), "unexpected", "", "")
        try check(denied["handoff"] as? Bool == true, "A new password field was not protected")
        try await check(evaluate("document.getElementById('ordinary').value") == "", "Filled a protected field")
        _ = try await evaluate("document.querySelector('dialog').showModal(); 'opened'")
        try await click(behind, expecting: "blocked")
        let modal = try await inspect()
        _ = try ref("Continue", in: named("Review", in: modal))
        try check((try? ref("Behind", in: modal)) == nil, "Exposed a background control")
        try await check(evaluate("document.body.dataset.hit") == "", "Dispatched behind an obstruction")
    }
}
